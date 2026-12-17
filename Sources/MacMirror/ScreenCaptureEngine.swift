import Foundation
import ScreenCaptureKit
import CoreImage
import CoreMedia
import CoreVideo
import CoreGraphics
import ImageIO
import os

struct DisplayInfo: Identifiable, Hashable, Sendable {
    let id: CGDirectDisplayID
    let name: String
    let width: Int
    let height: Int
}

enum StreamQuality: String, CaseIterable, Identifiable, Sendable {
    case fast = "Smooth (720p · 45fps)"
    case balanced = "Balanced (1080p · 30fps)"
    case crisp = "Crisp (1440p · 24fps)"

    var id: String { rawValue }

    var maxWidth: Int {
        switch self {
        case .fast: return 1280
        case .balanced: return 1728
        case .crisp: return 2304
        }
    }

    var fps: Int {
        switch self {
        case .fast: return 45
        case .balanced: return 30
        case .crisp: return 24
        }
    }

    var jpegQuality: Double {
        switch self {
        case .fast: return 0.58
        case .balanced: return 0.68
        case .crisp: return 0.78
        }
    }
}

/// Captures the Mac display with ScreenCaptureKit and encodes changed frames to JPEG.
final class ScreenCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let captureQueue = DispatchQueue(label: "com.macmirror.capture", qos: .userInteractive)
    private let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false
    ])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private let stateLock = OSAllocatedUnfairLock(initialState: EngineState())
    private var stream: SCStream?

    var onFrame: (@Sendable (Data) -> Void)?
    var onError: (@Sendable (String) -> Void)?

    private struct EngineState {
        var isRunning = false
        var jpegQuality: Double = 0.68
        var lastFrame: Data?
        var targetWidth: Int = 1728
        var targetHeight: Int = 1117
        var isProcessingFrame = false
    }

    static func availableDisplays() async throws -> [DisplayInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return content.displays.enumerated().map { idx, d in
            let mainTag = d.displayID == CGMainDisplayID() ? " (Main)" : ""
            return DisplayInfo(
                id: d.displayID,
                name: "Display \(idx + 1)\(mainTag) · \(d.width)×\(d.height)",
                width: d.width,
                height: d.height
            )
        }
    }

    func latestFrame() -> Data? {
        stateLock.withLock { $0.lastFrame }
    }

    func currentDimensions() -> (width: Int, height: Int) {
        stateLock.withLock { ($0.targetWidth, $0.targetHeight) }
    }

    func start(displayID: CGDirectDisplayID, quality: StreamQuality) async throws {
        await stop()

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw NSError(domain: "MacMirror", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display available to capture."])
        }

        let aspect = Double(scDisplay.height) / Double(max(1, scDisplay.width))
        let width = min(scDisplay.width * 2, quality.maxWidth) & ~1
        let height = max(2, Int((Double(width) * aspect).rounded()) & ~1)

        stateLock.withLock {
            $0.isRunning = true
            $0.jpegQuality = quality.jpegQuality
            $0.targetWidth = width
            $0.targetHeight = height
            $0.isProcessingFrame = false
        }

        let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(quality.fps))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = true
        config.queueDepth = 3

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        try await newStream.startCapture()
        self.stream = newStream
    }

    func stop() async {
        stateLock.withLock {
            $0.isRunning = false
        }
        if let activeStream = stream {
            stream = nil
            try? await activeStream.stopCapture()
        }
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }

        // Check frame status so we skip idle/blank buffers
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let first = attachments.first,
           let statusRaw = first[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let (shouldProcess, quality) = stateLock.withLock { state -> (Bool, Double) in
            guard state.isRunning, !state.isProcessingFrame else { return (false, state.jpegQuality) }
            state.isProcessingFrame = true
            return (true, state.jpegQuality)
        }
        guard shouldProcess else { return }

        defer {
            stateLock.withLock { $0.isProcessingFrame = false }
        }

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let options: [CIImageRepresentationOption: Any] = [
            kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality
        ]
        guard let jpegData = ciContext.jpegRepresentation(of: ciImage, colorSpace: colorSpace, options: options) else {
            return
        }

        stateLock.withLock { $0.lastFrame = jpegData }
        onFrame?(jpegData)
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let running = stateLock.withLock { state -> Bool in
            let was = state.isRunning
            state.isRunning = false
            return was
        }
        if running {
            onError?(error.localizedDescription)
        }
    }
}
