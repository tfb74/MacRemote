import CoreMedia
import Foundation
import MacRemoteKit
import ScreenCaptureKit
import WebRTC

/// Captures one display with ScreenCaptureKit and feeds the frames into a WebRTC video source.
///
/// Start, stop and limit changes run strictly one after another (`serial`), so a burst of
/// profile changes or a display switch can never leave two streams running (D18).
final class ScreenCapturer: NSObject {
    /// Resolution and frame rate at the source. `full` = native up to 3840 px: Retina MacBooks
    /// (≤ 3456 px) stream natively, so zooming in shows real detail; 5K/6K displays are scaled.
    private(set) var limits = VideoLimits.full
    /// Our own windows that must not appear in the stream (badge and privacy curtain).
    private(set) var excludedWindowIDs: Set<CGWindowID> = []

    private let source: RTCVideoSource
    private let rtcCapturer: RTCVideoCapturer
    private let queue = DispatchQueue(label: "macremote.capture")
    private var stream: SCStream?
    private var displayID: CGDirectDisplayID?
    private var displayPixelSize = (width: 0, height: 0)
    private var appliedLimits: VideoLimits?
    private var pending: Task<Void, Never>?
    /// The display the session wants; kept across failures so capture can come back.
    private var wantedDisplayID: CGDirectDisplayID?
    private var restartAttempt = 0
    private var lastFrame: CVPixelBuffer?
    private var lastFrameTime = Date.distantPast
    private var repeatTimer: DispatchSourceTimer?

    init(source: RTCVideoSource) {
        self.source = source
        self.rtcCapturer = RTCVideoCapturer(delegate: source)
        super.init()
    }

    @MainActor
    func start(displayID: CGDirectDisplayID) async throws {
        wantedDisplayID = displayID
        restartAttempt = 0
        var failure: Error?
        await serial {
            do { try await self.startNow(displayID: displayID) } catch { failure = error }
        }
        if let failure { throw failure }
    }

    /// Takes new limits; only the latest counts if several arrive in a row.
    @MainActor
    func apply(_ limits: VideoLimits) {
        self.limits = limits
        Task { await serial { await self.applyNow() } }
    }

    /// Changes which of our windows the stream leaves out; a running stream gets a new filter.
    @MainActor
    func setExcludedWindows(_ ids: Set<CGWindowID>) {
        guard ids != excludedWindowIDs else { return }
        excludedWindowIDs = ids
        Task {
            await serial {
                guard let stream = self.stream, let displayID = self.displayID,
                      let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                      let display = content.displays.first(where: { $0.displayID == displayID }) else { return }
                let excluded = content.windows.filter { self.excludedWindowIDs.contains($0.windowID) }
                do {
                    try await stream.updateContentFilter(SCContentFilter(display: display, excludingWindows: excluded))
                } catch {
                    Log.capture.error("Filter update failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    @MainActor
    func stop() async {
        wantedDisplayID = nil
        await serial { await self.stopNow() }
    }

    /// ScreenCaptureKit stops on its own when the Mac locks, sleeps its display or a
    /// display disappears. Keep trying (2 s, then every 5 s) until it works again or the
    /// session ends; the client keeps the last picture meanwhile.
    @MainActor
    private func scheduleRestart() {
        guard let displayID = wantedDisplayID else { return }
        restartAttempt += 1
        let attempt = restartAttempt
        let delay: Double = attempt == 1 ? 2 : 5
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard self.wantedDisplayID == displayID, self.restartAttempt == attempt else { return }
            await self.serial {
                do {
                    try await self.startNow(displayID: displayID)
                    Log.capture.info("Capture restarted after \(attempt) attempt(s)")
                    self.restartAttempt = 0
                } catch {
                    Log.capture.info("Capture restart \(attempt) failed: \(error.localizedDescription, privacy: .public)")
                    self.scheduleRestart()
                }
            }
        }
    }

    @MainActor
    private func serial(_ operation: @escaping @MainActor () async -> Void) async {
        let previous = pending
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        pending = task
        await task.value
    }

    @MainActor
    private func startNow(displayID: CGDirectDisplayID) async throws {
        await stopNow()

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw CaptureError.noDisplay
        }
        let excluded = content.windows.filter { excludedWindowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)
        let scale = CGFloat(filter.pointPixelScale)
        displayPixelSize = (Int(filter.contentRect.width * scale), Int(filter.contentRect.height * scale))

        let config = configuration(for: limits)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        Log.capture.info("Capturing display \(displayID) at \(config.width)x\(config.height), \(self.limits.maxFramesPerSecond) fps")
        self.stream = stream
        self.displayID = displayID
        appliedLimits = limits
        startRepeatTimer()
    }

    @MainActor
    private func applyNow() async {
        // Not running yet: the next start uses `limits` anyway.
        guard let stream, let displayID else { return }
        let wanted = limits
        guard sizeAndRate(wanted) != appliedLimits.map(sizeAndRate) else { return }
        let config = configuration(for: wanted)
        do {
            try await stream.updateConfiguration(config)
            appliedLimits = wanted
            Log.capture.info("Capture now \(config.width)x\(config.height), \(wanted.maxFramesPerSecond) fps")
        } catch {
            Log.capture.error("Capture update failed, restarting: \(error.localizedDescription, privacy: .public)")
            try? await startNow(displayID: displayID)
        }
    }

    @MainActor
    private func stopNow() async {
        repeatTimer?.cancel()
        repeatTimer = nil
        if let stream {
            try? await stream.stopCapture()
        }
        stream = nil
        displayID = nil
        appliedLimits = nil
        queue.sync { lastFrame = nil }
    }

    /// Only size and frame rate concern the capture; bitrate and pause are encoder settings.
    private func sizeAndRate(_ limits: VideoLimits) -> [Int] {
        [limits.maxPixelDimension, limits.maxFramesPerSecond]
    }

    private func configuration(for limits: VideoLimits) -> SCStreamConfiguration {
        let size = VideoLimits.scaledSize(width: displayPixelSize.width, height: displayPixelSize.height,
                                          maxDimension: limits.maxPixelDimension)
        let config = SCStreamConfiguration()
        config.width = size.width
        config.height = size.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(limits.maxFramesPerSecond))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        config.showsCursor = true
        config.queueDepth = 5
        return config
    }

    /// ScreenCaptureKit only delivers frames when the screen changes. Re-sending the
    /// last frame on a still screen lets the encoder refine it to full sharpness.
    private func startRepeatTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self, let frame = self.lastFrame, Date().timeIntervalSince(self.lastFrameTime) > 0.4 else { return }
            self.deliver(frame)
        }
        timer.resume()
        repeatTimer = timer
    }

    private func deliver(_ pixelBuffer: CVPixelBuffer) {
        let timestamp = Int64(CACurrentMediaTime() * 1_000_000_000)
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixelBuffer), rotation: ._0, timeStampNs: timestamp)
        source.capturer(rtcCapturer, didCapture: frame)
    }

    enum CaptureError: LocalizedError {
        case noDisplay
        var errorDescription: String? { String(localized: "No display found to capture.") }
    }
}

extension ScreenCapturer: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = pixelBuffer
        lastFrameTime = Date()
        deliver(pixelBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.capture.error("Capture stopped: \(error.localizedDescription, privacy: .public)")
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                // Only for the stream we are running; an old one may report late.
                guard stream === self.stream else { return }
                self.scheduleRestart()
            }
        }
    }
}
