import CoreMedia
import Foundation
import MacRemoteKit
import ScreenCaptureKit
import WebRTC

/// Captures one display with ScreenCaptureKit and feeds the frames into a WebRTC video source.
final class ScreenCapturer: NSObject {
    /// Longest edge of the stream in pixels. Retina MacBooks (≤ 3456 px) stream natively, so
    /// zooming in shows real detail; 5K/6K displays are scaled to stay within encoder limits.
    var maxDimension = 3840
    var framesPerSecond: Int32 = 30

    private let source: RTCVideoSource
    private let rtcCapturer: RTCVideoCapturer
    private let queue = DispatchQueue(label: "macremote.capture")
    private var stream: SCStream?
    private var lastFrame: CVPixelBuffer?
    private var lastFrameTime = Date.distantPast
    private var repeatTimer: DispatchSourceTimer?

    init(source: RTCVideoSource) {
        self.source = source
        self.rtcCapturer = RTCVideoCapturer(delegate: source)
        super.init()
    }

    func start(displayID: CGDirectDisplayID) async throws {
        await stop()

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw CaptureError.noDisplay
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let scale = CGFloat(filter.pointPixelScale)
        var width = filter.contentRect.width * scale
        var height = filter.contentRect.height * scale
        let longest = max(width, height)
        if longest > CGFloat(maxDimension) {
            let factor = CGFloat(maxDimension) / longest
            width *= factor
            height *= factor
        }

        let config = SCStreamConfiguration()
        // Encoders want even dimensions.
        config.width = Int(width) & ~1
        config.height = Int(height) & ~1
        config.minimumFrameInterval = CMTime(value: 1, timescale: framesPerSecond)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        config.showsCursor = true
        config.queueDepth = 5

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        Log.capture.info("Capturing display \(displayID) at \(config.width)x\(config.height)")
        self.stream = stream
        startRepeatTimer()
    }

    func stop() async {
        repeatTimer?.cancel()
        repeatTimer = nil
        if let stream {
            try? await stream.stopCapture()
        }
        stream = nil
        queue.sync { lastFrame = nil }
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
        var errorDescription: String? { "Kein Bildschirm zum Aufnehmen gefunden." }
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
    }
}
