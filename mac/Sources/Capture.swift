import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Captures one display with ScreenCaptureKit and hands over its luminance (greyscale) plane.
final class DisplayCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "kindlescreen.capture")
    /// (luma plane, bytesPerRow, width, height)
    var onFrame: ((UnsafePointer<UInt8>, Int, Int, Int) -> Void)?
    var onStop: ((Error) -> Void)?

    func start(displayID: CGDirectDisplayID, width: Int, height: Int, fps: Int32) async throws {
        await stop()
        var scDisplay: SCDisplay?
        // A newly created display can take a moment to show up.
        for _ in 0..<20 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            scDisplay = content.displays.first(where: { $0.displayID == displayID })
            if scDisplay != nil { break }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        guard let scDisplay else {
            throw NSError(domain: "KindleScreen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Kindle display not found"])
        }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange // plane 0 = greyscale
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: fps)
        cfg.showsCursor = true
        cfg.queueDepth = 4
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }

    func stop() async {
        if let s = stream {
            stream = nil
            try? await s.stopCapture()
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let infos = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = infos.first?[.status] as? Int,
              SCFrameStatus(rawValue: raw) == .complete,
              let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return }
        onFrame?(base.assumingMemoryBound(to: UInt8.self),
                 CVPixelBufferGetBytesPerRowOfPlane(pb, 0),
                 CVPixelBufferGetWidthOfPlane(pb, 0),
                 CVPixelBufferGetHeightOfPlane(pb, 0))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        NSLog("KindleScreen: capture stopped: \(error.localizedDescription)")
        self.stream = nil
        onStop?(error)
    }
}
