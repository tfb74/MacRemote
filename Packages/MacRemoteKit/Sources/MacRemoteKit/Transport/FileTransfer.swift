import CryptoKit
import Foundation
import WebRTC

public struct FileTransferProgress: Identifiable, Equatable, Sendable {
    public enum Direction: Sendable { case incoming, outgoing }

    public let id: UUID
    public let name: String
    public let size: Int64
    public var transferred: Int64
    public let direction: Direction

    public var fraction: Double { size > 0 ? Double(transferred) / Double(size) : 1 }
    public var isDone: Bool { transferred >= size }
}

/// Control frames (text) on the "files" channel; chunks are binary frames: 16-byte ID + data.
enum FileControl: Codable, Equatable {
    /// `purpose` "clipboard": put the content on the receiver's clipboard instead of saving it.
    case offer(id: UUID, name: String, size: Int64, purpose: String?)
    case complete(id: UUID, sha256: String)
    case cancel(id: UUID)
}

/// Sends and receives files over a dedicated, ordered and reliable data channel.
/// Callbacks arrive on the main queue.
public final class FileTransferManager: NSObject {
    public static let chunkSize = 64 * 1024
    /// Stop queueing while WebRTC still buffers this much; resume when it drains.
    static let highWater: UInt64 = 4 * 1024 * 1024

    public var onProgress: ((FileTransferProgress) -> Void)?
    /// A completed, checksum-verified file in `receiveDirectory`, plus its original name.
    public var onReceived: ((URL, String) -> Void)?
    public var onFailed: ((String) -> Void)?
    /// A verified file that was sent for the clipboard (`send(fileAt:purpose: .clipboard)`).
    public var onClipboardFile: ((URL) -> Void)?

    public static let clipboardPurpose = "clipboard"
    /// Limits for what the other side may push to us (D22): files, clipboard images (read into
    /// memory as a whole), parallel transfers, and room left on the disk.
    public static let maxFileSize: Int64 = 20 * 1024 * 1024 * 1024
    public static let maxClipboardSize: Int64 = 50 * 1024 * 1024
    static let maxIncoming = 4
    static let reservedDiskSpace: Int64 = 1024 * 1024 * 1024
    public var receiveDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("MacRemoteIncoming")

    private let queue = DispatchQueue(label: "macremote.files")
    private var channel: RTCDataChannel?
    private var pending: [(url: URL, purpose: String?, removeWhenDone: Bool)] = []
    private var current: Outgoing?
    /// Recently finished outgoing transfers, so a refusal that arrives late is still reported.
    private var finished: [(id: UUID, name: String)] = []
    private var incoming: [UUID: Incoming] = [:]
    /// Every incoming id of this session: a finished file must not be overwritten by a new offer
    /// with the same id while its delivery is still queued.
    private var usedIncomingIDs: Set<UUID> = []

    private final class Outgoing {
        let id = UUID()
        let url: URL
        let purpose: String?
        /// A temporary copy (e.g. a clipboard image): deleted once the transfer is over.
        let removeWhenDone: Bool
        let handle: FileHandle
        let size: Int64
        var sent: Int64 = 0
        var hasher = SHA256()
        var lastReport: Int64 = 0

        init(url: URL, purpose: String?, removeWhenDone: Bool) throws {
            self.url = url
            self.purpose = purpose
            self.removeWhenDone = removeWhenDone
            handle = try FileHandle(forReadingFrom: url)
            size = Int64((try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    private final class Incoming {
        let name: String
        let purpose: String?
        let size: Int64
        let url: URL
        let handle: FileHandle
        var received: Int64 = 0
        var hasher = SHA256()
        var lastReport: Int64 = 0

        init(name: String, purpose: String?, size: Int64, url: URL, handle: FileHandle) {
            self.name = name
            self.purpose = purpose
            self.size = size
            self.url = url
            self.handle = handle
        }
    }

    func attach(_ channel: RTCDataChannel) {
        queue.async {
            self.channel = channel
            channel.delegate = self
            self.pump()
        }
    }

    /// `removeWhenDone`: the file is a temporary copy made for sending; it is deleted afterwards,
    /// whatever the outcome, together with its folder if that ends up empty.
    public func send(fileAt url: URL, purpose: String? = nil, removeWhenDone: Bool = false) {
        queue.async {
            self.pending.append((url, purpose, removeWhenDone))
            self.pump()
        }
    }

    func close() {
        queue.async {
            if let job = self.current { self.end(job) }
            self.current = nil
            for item in self.pending where item.removeWhenDone { Self.removeTemporary(item.url) }
            self.pending.removeAll()
            for transfer in self.incoming.values {
                try? transfer.handle.close()
                try? FileManager.default.removeItem(at: transfer.url)
            }
            self.incoming.removeAll()
            self.channel = nil
        }
    }

    // MARK: Sending (on `queue`)

    private func pump() {
        guard let channel, channel.readyState == .open else { return }
        while true {
            if current == nil {
                guard !pending.isEmpty else { return }
                let next = pending.removeFirst()
                start(next.url, purpose: next.purpose, removeWhenDone: next.removeWhenDone)
                continue
            }
            guard let job = current else { return }
            guard channel.bufferedAmount < Self.highWater else { return } // resumes on drain
            let data: Data
            do {
                data = try job.handle.read(upToCount: Self.chunkSize) ?? Data()
            } catch {
                fail(job, String(localized: "The file could not be read: \(error.localizedDescription)", bundle: KitLocalization.bundle))
                continue
            }
            if data.isEmpty {
                finish(job)
                continue
            }
            job.hasher.update(data: data)
            job.sent += Int64(data.count)
            var frame = Self.idData(job.id)
            frame.append(data)
            channel.sendData(RTCDataBuffer(data: frame, isBinary: true))
            report(job.id, name: job.url.lastPathComponent, size: job.size, done: job.sent,
                   last: &job.lastReport, direction: .outgoing)
        }
    }

    private func start(_ url: URL, purpose: String?, removeWhenDone: Bool) {
        do {
            let job = try Outgoing(url: url, purpose: purpose, removeWhenDone: removeWhenDone)
            current = job
            sendControl(.offer(id: job.id, name: url.lastPathComponent, size: job.size, purpose: purpose))
            Log.session.info("Sending file \(url.lastPathComponent, privacy: .public) (\(job.size) bytes)")
        } catch {
            if removeWhenDone { Self.removeTemporary(url) }
            notifyFailure(String(localized: "\(url.lastPathComponent) could not be opened.", bundle: KitLocalization.bundle))
        }
    }

    /// Closes the file of an outgoing transfer and deletes it if it was a temporary copy.
    private func end(_ job: Outgoing) {
        try? job.handle.close()
        if job.removeWhenDone { Self.removeTemporary(job.url) }
    }

    private static func removeTemporary(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        // Only a per-file folder inside the temporary directory, never that directory itself.
        let folder = url.deletingLastPathComponent().standardizedFileURL
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL
        if folder.deletingLastPathComponent().path == temporary.path,
           (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func finish(_ job: Outgoing) {
        end(job)
        current = nil
        finished.append((job.id, Self.displayName(job)))
        if finished.count > 16 { finished.removeFirst() }
        sendControl(.complete(id: job.id, sha256: Self.hex(job.hasher.finalize())))
        var last: Int64 = -1
        report(job.id, name: job.url.lastPathComponent, size: job.size, done: job.size, last: &last, direction: .outgoing)
    }

    private func fail(_ job: Outgoing, _ message: String) {
        end(job)
        current = nil
        sendControl(.cancel(id: job.id))
        notifyFailure(message)
    }

    private func sendControl(_ control: FileControl) {
        guard let data = try? MessageCoder.encode(control) else { return }
        channel?.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    // MARK: Receiving (on `queue`)

    private func receive(_ buffer: RTCDataBuffer) {
        if buffer.isBinary {
            receiveChunk(buffer.data)
        } else if let control = try? MessageCoder.decode(FileControl.self, from: buffer.data) {
            receiveControl(control)
        }
    }

    func receiveControl(_ control: FileControl) {
        switch control {
        case let .offer(id, name, size, purpose):
            // Never trust the sender's name as a path.
            let safeName = FileNames.safeIncomingName(name)
            // A repeated offer for a running transfer is ignored, not answered with a cancel.
            guard incoming[id] == nil else { return }
            if let reason = refusal(size: size, purpose: purpose, isDuplicate: usedIncomingIDs.contains(id)) {
                sendControl(.cancel(id: id))
                notifyFailure(String(localized: "\(safeName) refused: \(reason)", bundle: KitLocalization.bundle,
                                     comment: "Incoming file refused; arguments are a file name and the reason."))
                return
            }
            usedIncomingIDs.insert(id)
            let folder = receiveDirectory.appendingPathComponent(id.uuidString)
            let url = folder.appendingPathComponent(safeName)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: url.path, contents: nil)
                incoming[id] = Incoming(name: safeName, purpose: purpose, size: size, url: url,
                                        handle: try FileHandle(forWritingTo: url))
            } catch {
                notifyFailure(String(localized: "\(safeName) could not be saved.", bundle: KitLocalization.bundle))
            }
        case let .complete(id, sha256):
            guard let transfer = incoming.removeValue(forKey: id) else { return }
            try? transfer.handle.close()
            if Self.hex(transfer.hasher.finalize()) == sha256, transfer.received == transfer.size {
                var last: Int64 = -1
                report(id, name: transfer.name, size: transfer.size, done: transfer.size, last: &last, direction: .incoming)
                Log.session.info("Received file \(transfer.name, privacy: .public) (\(transfer.size) bytes), checksum ok")
                let url = transfer.url
                if transfer.purpose == Self.clipboardPurpose {
                    DispatchQueue.main.async { self.onClipboardFile?(url) }
                } else {
                    DispatchQueue.main.async { self.onReceived?(url, transfer.name) }
                }
            } else {
                try? FileManager.default.removeItem(at: transfer.url)
                notifyFailure(String(localized: "\(transfer.name) arrived damaged.", bundle: KitLocalization.bundle))
            }
        case let .cancel(id):
            if let job = current, job.id == id {
                // The receiver refused our file.
                end(job)
                current = nil
                notifyFailure(String(localized: "\(Self.displayName(job)) was refused by the other side.", bundle: KitLocalization.bundle, comment: "Outgoing file refused by the receiver; argument is a file name."))
                pump()
                return
            }
            if let index = finished.firstIndex(where: { $0.id == id }) {
                notifyFailure(String(localized: "\(finished.remove(at: index).name) was refused by the other side.", bundle: KitLocalization.bundle, comment: "Outgoing file refused by the receiver; argument is a file name."))
                return
            }
            guard let transfer = incoming.removeValue(forKey: id) else { return }
            try? transfer.handle.close()
            try? FileManager.default.removeItem(at: transfer.url)
            notifyFailure(String(localized: "Transfer of \(transfer.name) was cancelled.", bundle: KitLocalization.bundle))
        }
    }

    func receiveChunk(_ frame: Data) {
        guard frame.count > 16, let id = Self.uuid(frame.prefix(16)), let transfer = incoming[id] else { return }
        let data = frame.dropFirst(16)
        // More than announced: the size checks would mean nothing otherwise.
        guard transfer.received + Int64(data.count) <= transfer.size else {
            incoming[id] = nil
            try? transfer.handle.close()
            try? FileManager.default.removeItem(at: transfer.url)
            sendControl(.cancel(id: id))
            notifyFailure(String(localized: "\(transfer.name) was larger than announced and was discarded.", bundle: KitLocalization.bundle, comment: "Incoming file sent more data than offered; argument is a file name."))
            return
        }
        do {
            try transfer.handle.write(contentsOf: data)
        } catch {
            // Disk full or similar: drop the partial file and stop the sender.
            incoming[id] = nil
            try? transfer.handle.close()
            try? FileManager.default.removeItem(at: transfer.url)
            sendControl(.cancel(id: id))
            notifyFailure(String(localized: "\(transfer.name) could not be written.", bundle: KitLocalization.bundle))
            return
        }
        transfer.hasher.update(data: data)
        transfer.received += Int64(data.count)
        report(id, name: transfer.name, size: transfer.size, done: transfer.received,
               last: &transfer.lastReport, direction: .incoming)
    }

    // MARK: Helpers

    /// nil if an offer may be accepted, else the reason.
    func refusal(size: Int64, purpose: String?, isDuplicate: Bool) -> String? {
        if isDuplicate || size < 0 { return String(localized: "invalid", bundle: KitLocalization.bundle, comment: "Reason an incoming file was refused.") }
        if purpose == Self.clipboardPurpose, size > Self.maxClipboardSize { return String(localized: "too large for the clipboard", bundle: KitLocalization.bundle, comment: "Reason an incoming file was refused.") }
        if size > Self.maxFileSize { return String(localized: "larger than 20 GB", bundle: KitLocalization.bundle, comment: "Reason an incoming file was refused.") }
        if incoming.count >= Self.maxIncoming { return String(localized: "too many transfers at once", bundle: KitLocalization.bundle, comment: "Reason an incoming file was refused.") }
        let free = (try? receiveDirectory.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        // Space already promised to running transfers counts as taken.
        let promised = incoming.values.reduce(Int64(0)) { $0 + max($1.size - $1.received, 0) }
        // Unknown free space counts as none: better a refused file than a full disk.
        if size > (free ?? 0) - Self.reservedDiskSpace - promised { return String(localized: "not enough free space", bundle: KitLocalization.bundle, comment: "Reason an incoming file was refused.") }
        return nil
    }

    /// Clipboard images travel as temporary files; their names mean nothing to the user.
    private static func displayName(_ job: Outgoing) -> String {
        job.purpose == clipboardPurpose
            ? String(localized: "Clipboard image", bundle: KitLocalization.bundle, comment: "Name shown for an image sent from the clipboard.")
            : job.url.lastPathComponent
    }

    /// At most every 256 KB, plus the final state.
    private func report(_ id: UUID, name: String, size: Int64, done: Int64, last: inout Int64,
                        direction: FileTransferProgress.Direction) {
        guard done - last >= 256 * 1024 || done >= size else { return }
        last = done
        let progress = FileTransferProgress(id: id, name: name, size: size, transferred: done, direction: direction)
        DispatchQueue.main.async { self.onProgress?(progress) }
    }

    private func notifyFailure(_ message: String) {
        Log.session.error("File transfer: \(message, privacy: .public)")
        DispatchQueue.main.async { self.onFailed?(message) }
    }

    static func idData(_ id: UUID) -> Data {
        withUnsafeBytes(of: id.uuid) { Data($0) }
    }

    static func uuid(_ data: Data) -> UUID? {
        guard data.count == 16 else { return nil }
        var bytes: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &bytes) { $0.copyBytes(from: data) }
        return UUID(uuid: bytes)
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

extension FileTransferManager: RTCDataChannelDelegate {
    public func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .open { queue.async { self.pump() } }
    }

    public func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        queue.async { self.receive(buffer) }
    }

    public func dataChannel(_ dataChannel: RTCDataChannel, didChangeBufferedAmount amount: UInt64) {
        queue.async { self.pump() }
    }
}
