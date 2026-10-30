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
    public var receiveDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("MacRemoteIncoming")

    private let queue = DispatchQueue(label: "macremote.files")
    private var channel: RTCDataChannel?
    private var pending: [(url: URL, purpose: String?)] = []
    private var current: Outgoing?
    private var incoming: [UUID: Incoming] = [:]

    private final class Outgoing {
        let id = UUID()
        let url: URL
        let purpose: String?
        let handle: FileHandle
        let size: Int64
        var sent: Int64 = 0
        var hasher = SHA256()
        var lastReport: Int64 = 0

        init(url: URL, purpose: String?) throws {
            self.url = url
            self.purpose = purpose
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

    public func send(fileAt url: URL, purpose: String? = nil) {
        queue.async {
            self.pending.append((url, purpose))
            self.pump()
        }
    }

    func close() {
        queue.async {
            try? self.current?.handle.close()
            self.current = nil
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
                start(next.url, purpose: next.purpose)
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

    private func start(_ url: URL, purpose: String?) {
        do {
            let job = try Outgoing(url: url, purpose: purpose)
            current = job
            sendControl(.offer(id: job.id, name: url.lastPathComponent, size: job.size, purpose: purpose))
            Log.session.info("Sending file \(url.lastPathComponent, privacy: .public) (\(job.size) bytes)")
        } catch {
            notifyFailure(String(localized: "\(url.lastPathComponent) could not be opened.", bundle: KitLocalization.bundle))
        }
    }

    private func finish(_ job: Outgoing) {
        try? job.handle.close()
        current = nil
        sendControl(.complete(id: job.id, sha256: Self.hex(job.hasher.finalize())))
        var last: Int64 = -1
        report(job.id, name: job.url.lastPathComponent, size: job.size, done: job.size, last: &last, direction: .outgoing)
    }

    private func fail(_ job: Outgoing, _ message: String) {
        try? job.handle.close()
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

    private func receiveControl(_ control: FileControl) {
        switch control {
        case let .offer(id, name, size, purpose):
            // Never trust the sender's name as a path.
            let safeName = FileNames.safeIncomingName(name)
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
            guard let transfer = incoming.removeValue(forKey: id) else { return }
            try? transfer.handle.close()
            try? FileManager.default.removeItem(at: transfer.url)
            notifyFailure(String(localized: "Transfer of \(transfer.name) was cancelled.", bundle: KitLocalization.bundle))
        }
    }

    private func receiveChunk(_ frame: Data) {
        guard frame.count > 16, let id = Self.uuid(frame.prefix(16)), let transfer = incoming[id] else { return }
        let data = frame.dropFirst(16)
        do {
            try transfer.handle.write(contentsOf: data)
        } catch {
            incoming[id] = nil
            notifyFailure(String(localized: "\(transfer.name) could not be written.", bundle: KitLocalization.bundle))
            return
        }
        transfer.hasher.update(data: data)
        transfer.received += Int64(data.count)
        report(id, name: transfer.name, size: transfer.size, done: transfer.received,
               last: &transfer.lastReport, direction: .incoming)
    }

    // MARK: Helpers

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
