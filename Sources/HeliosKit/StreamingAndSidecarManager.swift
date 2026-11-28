import Foundation
import AppKit
import QuartzCore
import CoreImage
import CoreMedia
import ScreenCaptureKit
import CHeliosBridge

// MARK: - Window / Display Real-Time Stream Session (PiP, Teleprompter, Portrait Sidecar)

public final class ActiveStreamSession: NSObject, SCStreamOutput, SCStreamDelegate {
    public var config: StreamSessionConfig
    private var scStream: SCStream?
    private let videoQueue = DispatchQueue(label: "com.helios.stream.video", qos: .userInteractive)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private(set) var window: NSPanel?
    private var displayLayer: CALayer?
    public var customCIFilterChain: [CIFilter] = []

    public init(config: StreamSessionConfig) {
        self.config = config
        super.init()
    }

    @MainActor
    public func setupWindow(initialRect: CGRect = CGRect(x: 120, y: 120, width: 640, height: 360)) {
        let style: NSWindow.StyleMask = config.isPiP
            ? [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel]
            : [.borderless, .nonactivatingPanel]

        let panel = NSPanel(
            contentRect: initialRect,
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        panel.title = config.title
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = config.alwaysOnTop
        panel.level = config.alwaysOnTop ? .floating : .normal
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.alphaValue = CGFloat(config.opacity)
        panel.ignoresMouseEvents = config.clickThrough
        panel.backgroundColor = .black

        let hostView = NSView(frame: initialRect)
        hostView.wantsLayer = true
        let renderLayer = CALayer()
        renderLayer.frame = hostView.bounds
        renderLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        renderLayer.contentsGravity = .resizeAspect
        renderLayer.magnificationFilter = config.integerScaling ? .nearest : .linear
        renderLayer.minificationFilter = config.integerScaling ? .nearest : .trilinear
        hostView.layer?.addSublayer(renderLayer)

        panel.contentView = hostView
        self.window = panel
        self.displayLayer = renderLayer
        applyLayerTransforms()
        panel.orderFrontRegardless()
    }

    @MainActor
    public func applyUpdatedConfig(_ newConfig: StreamSessionConfig) {
        self.config = newConfig
        guard let panel = window, let layer = displayLayer else { return }
        panel.alphaValue = CGFloat(newConfig.opacity)
        panel.ignoresMouseEvents = newConfig.clickThrough
        panel.level = newConfig.alwaysOnTop ? .floating : .normal
        layer.magnificationFilter = newConfig.integerScaling ? .nearest : .linear
        applyLayerTransforms()
    }

    @MainActor
    private func applyLayerTransforms() {
        guard let layer = displayLayer else { return }
        var transform = CATransform3DIdentity
        let sx: CGFloat = config.flipHorizontal ? -1.0 : 1.0
        let sy: CGFloat = config.flipVertical ? -1.0 : 1.0
        transform = CATransform3DScale(transform, sx, sy, 1.0)
        if config.rotationDegrees != 0 {
            let radians = CGFloat(Double(config.rotationDegrees) * .pi / 180.0)
            transform = CATransform3DRotate(transform, radians, 0, 0, 1)
        }
        layer.transform = transform
    }

    public func startCapture() async throws {
        let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let filter: SCContentFilter
        var pixelWidth = 1920
        var pixelHeight = 1080

        switch config.sourceKind {
        case .window:
            guard let wid = config.sourceWindowID,
                  let scWin = shareable.windows.first(where: { $0.windowID == wid }) else {
                throw NSError(domain: "com.helios.stream", code: -2, userInfo: [NSLocalizedDescriptionKey: "未找到指定的源窗口 (WindowID)。"])
            }
            filter = SCContentFilter(desktopIndependentWindow: scWin)
            pixelWidth = max(320, Int(scWin.frame.width * 2))
            pixelHeight = max(240, Int(scWin.frame.height * 2))

        case .display:
            let targetDid = config.sourceDisplayID ?? CGMainDisplayID()
            guard let scDisp = shareable.displays.first(where: { $0.displayID == targetDid }) ?? shareable.displays.first else {
                throw NSError(domain: "com.helios.stream", code: -3, userInfo: [NSLocalizedDescriptionKey: "未找到可捕获的源屏幕。"])
            }
            filter = SCContentFilter(display: scDisp, excludingWindows: [])
            pixelWidth = max(640, scDisp.width * 2)
            pixelHeight = max(480, scDisp.height * 2)
        }

        let scConfig = SCStreamConfiguration()
        scConfig.width = pixelWidth
        scConfig.height = pixelHeight
        scConfig.showsCursor = config.showCursor
        scConfig.queueDepth = 4
        let fps = max(1, min(120, config.fpsTarget == 0 ? 120 : config.fpsTarget))
        scConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))

        if let crop = config.cropNormalizedRect {
            scConfig.sourceRect = CGRect(
                x: crop.origin.x * CGFloat(pixelWidth / 2),
                y: crop.origin.y * CGFloat(pixelHeight / 2),
                width: crop.width * CGFloat(pixelWidth / 2),
                height: crop.height * CGFloat(pixelHeight / 2)
            )
        }

        let stream = SCStream(filter: filter, configuration: scConfig, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        try await stream.startCapture()
        self.scStream = stream
    }

    public func stopCapture() {
        let stream = scStream
        scStream = nil
        Task {
            try? await stream?.stopCapture()
        }
        DispatchQueue.main.async { [weak self] in
            self?.window?.close()
            self?.window = nil
        }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard outputType == .screen,
              let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        if customCIFilterChain.isEmpty {
            // Zero-copy IOSurface presentation directly on CALayer!
            if let ioSurface = CVPixelBufferGetIOSurface(imageBuffer)?.takeUnretainedValue() {
                DispatchQueue.main.async { [weak self] in
                    self?.displayLayer?.contents = ioSurface
                }
            }
        } else {
            var ciImg = CIImage(cvImageBuffer: imageBuffer)
            for f in customCIFilterChain {
                f.setValue(ciImg, forKey: kCIInputImageKey)
                if let out = f.outputImage {
                    ciImg = out
                }
            }
            if let cgImg = ciContext.createCGImage(ciImg, from: ciImg.extent) {
                DispatchQueue.main.async { [weak self] in
                    self?.displayLayer?.contents = cgImg
                }
            }
        }
    }
}

// MARK: - Streaming & Sidecar Manager

public struct SidecarDeviceInfo: Identifiable, Codable, Equatable, Sendable {
    public var id: String { uuid }
    public let uuid: String
    public let name: String
    public let model: String
    public let isConnected: Bool
}

public final class StreamingAndSidecarManager: ObservableObject {
    @Published public private(set) var sessions: [Int: StreamSessionConfig] = [:]
    @Published public private(set) var sidecarDevices: [SidecarDeviceInfo] = []

    private var activeRunners: [Int: ActiveStreamSession] = [:]

    public init() {
        refreshSidecarDevices()
    }

    public var isSidecarSupported: Bool {
        ODSidecarIsSupported()
    }

    @discardableResult
    public func refreshSidecarDevices() -> [SidecarDeviceInfo] {
        let rawList = ODSidecarListDevices()
        let parsed: [SidecarDeviceInfo] = rawList.map { dict in
            SidecarDeviceInfo(
                uuid: (dict["uuid"] as? String) ?? "",
                name: (dict["name"] as? String) ?? "iPad",
                model: (dict["model"] as? String) ?? "iPad",
                isConnected: (dict["connected"] as? Bool) ?? false
            )
        }
        sidecarDevices = parsed
        return parsed
    }

    public func setSidecarConnected(specifier: String, connected: Bool, completion: ((Bool, String?) -> Void)? = nil) {
        ODSidecarSetConnected(specifier, connected) { [weak self] ok, errMsg in
            DispatchQueue.main.async {
                self?.refreshSidecarDevices()
                completion?(ok, errMsg)
            }
        }
    }

    @MainActor
    public func startStream(_ config: StreamSessionConfig, filters: [CIFilter] = []) async throws {
        stopStream(specifierID: config.specifierID)
        let runner = ActiveStreamSession(config: config)
        runner.customCIFilterChain = filters
        runner.setupWindow()
        try await runner.startCapture()
        activeRunners[config.specifierID] = runner
        sessions[config.specifierID] = config
        ConsoleLogger.shared.log(.info, category: "Stream", "已启动画面流 #\(config.specifierID) (\(config.title))")
    }

    public func stopStream(specifierID: Int) {
        if let existing = activeRunners.removeValue(forKey: specifierID) {
            existing.stopCapture()
        }
        sessions.removeValue(forKey: specifierID)
    }

    public func stopAllStreams() {
        for id in Array(activeRunners.keys) {
            stopStream(specifierID: id)
        }
    }

    /// One-click Portrait Sidecar helper: creates a 3:4 portrait Virtual Screen so landscape Sidecar iPad can display rotated portrait desktop!
    @MainActor
    public func setupPortraitSidecarWorkflow(
        virtualManager: VirtualScreenManager,
        sidecarTargetFrame: CGRect? = nil
    ) async throws -> VirtualScreenDefinition {
        let portraitDef = VirtualScreenDefinition(
            name: "Helios Portrait Sidecar",
            aspectWidth: 3,
            aspectHeight: 4,
            diagonalInches: 12.9,
            hiDPI: true,
            refreshRate: 60.0,
            useCustomResolutionList: true,
            customResolutions: ["1536x2048", "1024x1366"]
        )
        let created = try virtualManager.createVirtualScreen(portraitDef, connectImmediately: true)
        if let vdID = virtualManager.activeDisplayIDsByDefID[created.id] {
            let streamCfg = StreamSessionConfig(
                specifierID: 99,
                title: "Portrait Sidecar Stream",
                sourceKind: .display,
                sourceDisplayID: vdID,
                isPiP: false,
                fpsTarget: 60,
                showCursor: true,
                rotationDegrees: 90,
                alwaysOnTop: true
            )
            try? await startStream(streamCfg)
        }
        return created
    }
}
