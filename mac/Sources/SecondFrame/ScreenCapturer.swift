import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Captures one display with ScreenCaptureKit, delivering NV12 pixel buffers.
final class ScreenCapturer: NSObject, SCStreamOutput, SCStreamDelegate {
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)?
    var onStop: ((Error?) -> Void)?

    private var stream: SCStream?
    private var streamConfig: SCStreamConfiguration?
    private var showsCursor = true
    private let queue = DispatchQueue(label: "sf.capture", qos: .userInteractive)

    func start(displayID: CGDirectDisplayID, width: Int, height: Int, fps: Int) async throws {
        var display: SCDisplay?
        // A freshly created virtual display takes a moment to show up.
        for _ in 0..<50 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            display = content.displays.first { $0.displayID == displayID }
            if display != nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let display else { throw NSError(domain: "SecondFrame", code: 1,
                                               userInfo: [NSLocalizedDescriptionKey: "Display \(displayID) not found by ScreenCaptureKit"]) }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        cfg.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.queueDepth = 5
        cfg.showsCursor = true
        cfg.scalesToFit = true
        cfg.capturesAudio = false
        if #available(macOS 14.0, *) { cfg.captureResolution = .best }

        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        streamConfig = cfg
        showsCursor = true
        stream = s
        Log.info("Capture started: display \(displayID) -> \(width)x\(height) @\(fps)fps")
    }

    func setShowsCursor(_ show: Bool) {
        queue.async {
            guard self.showsCursor != show, let s = self.stream, let cfg = self.streamConfig else { return }
            self.showsCursor = show
            cfg.showsCursor = show
            Task { try? await s.updateConfiguration(cfg) }
        }
    }

    func stop() {
        guard let s = stream else { return }
        stream = nil
        streamConfig = nil
        s.stopCapture { _ in }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = arr.first,
              let raw = info[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw), status == .complete,
              let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        onFrame?(pb, CMSampleBufferGetPresentationTimeStamp(sb))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.info("Capture stopped: \(error.localizedDescription)")
        onStop?(error)
    }
}
