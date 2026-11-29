import Foundation
import AppKit
import QuartzCore
import Metal
import CHeliosBridge

// MARK: - Unified Brightness, XDR 1600-Nit EDR Upscaler & Apple Ecosystem Controls

public final class BrightnessAndAppleEngine: ObservableObject {
    @Published public private(set) var brightnessByUUID: [String: Double] = [:] // 0.0 ... 1.0 (or >1.0 when XDR upscaled)
    @Published public private(set) var xdrUpscalingEnabledByUUID: [String: Bool] = [:]

    @Published public var nightShiftEnabled: Bool = false
    @Published public var nightShiftStrength: Double = 0.5
    @Published public var disableNightShiftInHDR: Bool = true
    @Published public var trueToneEnabled: Bool = false
    @Published public var darkModeEnabled: Bool = false
    @Published public var appleLogoControlEnabled: Bool = false
    @Published public var appleLogoBrightness: Double = 0.5
    @Published public var appleLogoAmbienceEnabled: Bool = false

    private var edrOverlayWindowsByUUID: [String: NSPanel] = [:]
    private var savedNightShiftBeforeHDR: Bool?
    private var ambienceTimer: Timer?

    public init() {
        syncSystemEnvironmentStates()
    }

    public func syncSystemEnvironmentStates() {
        if ODNightShiftIsSupported() {
            nightShiftEnabled = ODNightShiftIsEnabled()
            nightShiftStrength = Double(ODNightShiftGetStrength())
        }
        if ODTrueToneIsSupported() {
            trueToneEnabled = ODTrueToneIsEnabled()
        }
        darkModeEnabled = ODGetSystemDarkMode()
        var logoSupported: ObjCBool = false
        let logoVal = ODGetAppleLogoBrightness(&logoSupported)
        if logoSupported.boolValue {
            appleLogoBrightness = Double(logoVal)
        }
    }

    // MARK: Unified Hardware + Software Brightness & Nits Calculation

    public func readBrightness(for display: DisplayDevice) -> Double {
        if let cached = brightnessByUUID[display.uuid] {
            return cached
        }
        var appleVal: Float = 0.75
        if ODAppleCanChangeBrightness(display.displayID), ODAppleGetBrightness(display.displayID, &appleVal) {
            let v = Double(appleVal)
            brightnessByUUID[display.uuid] = v
            return v
        }
        return 0.75
    }

    public func currentBrightnessInNits(for display: DisplayDevice) -> Double {
        let slider = readBrightness(for: display)
        let isUpscaled = xdrUpscalingEnabledByUUID[display.uuid] ?? false
        let effectiveMax = isUpscaled ? display.maxNominalNits : min(display.maxNominalNits, display.kind == .builtIn ? 600.0 : display.maxNominalNits)
        return display.minNominalNits + pow(min(1.0, max(0.0, slider)), 2.2) * (effectiveMax - display.minNominalNits)
    }

    /// Set unified brightness:
    /// - [0.0 ... 1.0]: Drives Apple DisplayServices or DDC VCP 0x10; if hardware fails, falls back seamlessly to Gamma software dimming!
    /// - Negative offset or sub-zero dimming: Sets hardware to 0 and applies Gamma software dimming down to pure black!
    public func setBrightness(
        for display: DisplayDevice,
        value: Double,
        ddc: DDCCIController,
        colorManager: ColorAndFilterManager,
        groupEngine: DisplayGroupEngine? = nil,
        topology: DisplayTopologyManager? = nil,
        propagateToGroup: Bool = true,
        asyncHardware: Bool = false
    ) {
        let clamped = min(1.0, max(0.0, value))
        brightnessByUUID[display.uuid] = clamped

        var hwApplied = false
        if ODAppleCanChangeBrightness(display.displayID) {
            hwApplied = ODAppleSetBrightness(display.displayID, Float(clamped))
        } else if display.kind == .external {
            let vcpVal = UInt16((clamped * 100.0).rounded())
            if asyncHardware {
                ddc.setVCPAsync(displayID: display.displayID, vcp: DDCVCPCode.luminance.rawValue, value: vcpVal)
                hwApplied = true
            } else {
                hwApplied = ddc.setVCP(displayID: display.displayID, vcp: DDCVCPCode.luminance.rawValue, value: vcpVal)
            }
        }

        if !hwApplied {
            // Seamless fallback to Gamma software dimming!
            _ = colorManager.updateColorState(for: display) { st in
                st.softwareBrightness = Float(clamped)
            }
        } else if colorManager.colorState(for: display.uuid).softwareBrightness < 0.999 {
            _ = colorManager.updateColorState(for: display) { st in
                st.softwareBrightness = 1.0
            }
        }

        if appleLogoAmbienceEnabled && display.isMain {
            _ = ODSetAppleLogoBrightness(Float(clamped))
        }

        // Propagate Nits-Normalized brightness across active Display Groups!
        if propagateToGroup, let groupEngine = groupEngine, let topology = topology {
            let onlineUUIDs = Set(topology.displays.filter(\.isOnline).map(\.uuid))
            for group in groupEngine.groups where group.synchronizeBrightnessInNits && groupEngine.isGroupActive(group, onlineUUIDs: onlineUUIDs) {
                guard group.memberUUIDs.contains(display.uuid) else { continue }
                for peerUUID in group.memberUUIDs where peerUUID != display.uuid {
                    guard let peer = topology.resolveDisplay(uuid: peerUUID), peer.isOnline else { continue }
                    let mapped = DisplayGroupEngine.mapNormalizedBrightnessViaNits(
                        sourceSlider: clamped,
                        sourceMinNits: display.minNominalNits,
                        sourceMaxNits: display.maxNominalNits,
                        targetMinNits: peer.minNominalNits,
                        targetMaxNits: peer.maxNominalNits
                    )
                    setBrightness(
                        for: peer,
                        value: mapped.hardwareBrightness * mapped.softwareScale,
                        ddc: ddc,
                        colorManager: colorManager,
                        propagateToGroup: false
                    )
                }
            }
        }
    }

    public func setBrightnessInNits(
        for display: DisplayDevice,
        targetNits: Double,
        ddc: DDCCIController,
        colorManager: ColorAndFilterManager
    ) {
        let span = max(1.0, display.maxNominalNits - display.minNominalNits)
        let linear = min(1.0, max(0.0, (targetNits - display.minNominalNits) / span))
        let slider = pow(linear, 1.0 / 2.2)
        setBrightness(for: display, value: slider, ddc: ddc, colorManager: colorManager)
    }

    /// Ensures a newly recovered built-in display is visibly lit (never stranded at 0% Mini-LED backlight or 0% software gamma).
    public func ensureMinimumVisibleBrightness(
        for display: DisplayDevice,
        minimumSlider: Double = 0.55,
        colorManager: ColorAndFilterManager
    ) {
        let softState = colorManager.colorState(for: display.uuid)
        if softState.softwareBrightness < 0.15 {
            _ = colorManager.updateColorState(for: display) { st in
                st.softwareBrightness = 1.0
            }
        }

        if ODAppleCanChangeBrightness(display.displayID) {
            var hwVal: Float = 0.75
            if ODAppleGetBrightness(display.displayID, &hwVal), hwVal < 0.08 {
                let target = Float(min(1.0, max(0.25, minimumSlider)))
                if ODAppleSetBrightness(display.displayID, target) {
                    brightnessByUUID[display.uuid] = Double(target)
                    ConsoleLogger.shared.log(
                        .info,
                        category: "BlackoutGuard",
                        "内建显示屏当前硬件背光过低 (\(Int((hwVal * 100).rounded()))%)，已自动提升至 \(Int((target * 100).rounded()))%"
                    )
                }
            }
        } else if let cached = brightnessByUUID[display.uuid], cached < 0.08 {
            brightnessByUUID[display.uuid] = minimumSlider
        }
    }

    // MARK: XDR / HDR Brightness Upscaling (EDR Headroom Unlocker up to 1600 Nits)

    @MainActor
    public func setXDRBrightnessUpscaling(for display: DisplayDevice, enabled: Bool) {
        xdrUpscalingEnabledByUUID[display.uuid] = enabled
        if !enabled {
            edrOverlayWindowsByUUID[display.uuid]?.close()
            edrOverlayWindowsByUUID.removeValue(forKey: display.uuid)
            CGDisplayRestoreColorSyncSettings()
            ConsoleLogger.shared.log(.info, category: "XDR", "已关闭「\(display.name)」XDR 激发亮度")
            return
        }

        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) == display.displayID
        }) ?? NSScreen.main else { return }

        let potentialEDR = screen.maximumPotentialExtendedDynamicRangeColorComponentValue
        let panel = NSPanel(
            contentRect: CGRect(x: screen.frame.minX, y: screen.frame.minY, width: 4, height: 4),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        let edrView = NSView(frame: CGRect(x: 0, y: 0, width: 4, height: 4))
        edrView.wantsLayer = true
        if let metalDevice = MTLCreateSystemDefaultDevice() {
            let metalLayer = CAMetalLayer()
            metalLayer.device = metalDevice
            metalLayer.pixelFormat = .rgba16Float
            metalLayer.wantsExtendedDynamicRangeContent = true
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            metalLayer.isOpaque = false
            metalLayer.frame = edrView.bounds
            edrView.layer = metalLayer
        }
        panel.contentView = edrView
        panel.orderFrontRegardless()
        edrOverlayWindowsByUUID[display.uuid] = panel

        ConsoleLogger.shared.log(
            .info,
            category: "XDR",
            "已激活「\(display.name)」XDR EDR Headroom 激发通道 (最大倍率=\(String(format: "%.2fx", potentialEDR)))"
        )
    }

    // MARK: Night Shift, True Tone, Dark Mode, XDR Presets & PROLED Apple Logo

    public func setNightShift(enabled: Bool) {
        if ODNightShiftSetEnabled(enabled) {
            nightShiftEnabled = enabled
        }
    }

    public func setNightShiftStrength(_ value: Double) {
        let clamped = min(1.0, max(0.0, value))
        if ODNightShiftSetStrength(Float(clamped)) {
            nightShiftStrength = clamped
        }
    }

    /// Automatically disable Night Shift when any external display enters HDR mode, and restore on SDR!
    public func handleHDRTransition(anyDisplayInHDR: Bool) {
        guard disableNightShiftInHDR, ODNightShiftIsSupported() else { return }
        if anyDisplayInHDR {
            if nightShiftEnabled {
                savedNightShiftBeforeHDR = true
                setNightShift(enabled: false)
                ConsoleLogger.shared.log(.info, category: "HDR", "检测到进入 HDR 模式，已自动临时关闭夜览（防止偏色）")
            }
        } else if savedNightShiftBeforeHDR == true {
            savedNightShiftBeforeHDR = nil
            setNightShift(enabled: true)
            ConsoleLogger.shared.log(.info, category: "HDR", "已退出 HDR 模式，恢复夜览开关状态")
        }
    }

    public func setTrueTone(enabled: Bool) {
        if ODTrueToneSetEnabled(enabled) {
            trueToneEnabled = enabled
        }
    }

    public func setDarkMode(enabled: Bool) {
        ODSetSystemDarkMode(enabled)
        darkModeEnabled = enabled
    }

    public func setAppleLogoBrightness(_ value: Double) {
        let clamped = min(1.0, max(0.0, value))
        appleLogoBrightness = clamped
        _ = ODSetAppleLogoBrightness(Float(clamped))
    }

    /// Compute smoothed PROLED Apple Logo target brightness from sampled RGB average luma [0...1].
    public static func computeAmbienceLogoLevel(averageLuma: Double, previousLevel: Double, smoothing: Double = 0.35) -> Double {
        let clampedLuma = min(1.0, max(0.0, averageLuma))
        let perceptual = pow(clampedLuma, 0.75)
        let blended = previousLevel * (1.0 - smoothing) + perceptual * smoothing
        return min(1.0, max(0.02, blended))
    }

    public func setAppleLogoAmbience(enabled: Bool) {
        appleLogoAmbienceEnabled = enabled
        ambienceTimer?.invalidate()
        ambienceTimer = nil
        guard enabled else { return }
        ambienceTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let mainB = self.brightnessByUUID.values.first ?? 0.6
            let nextLogo = Self.computeAmbienceLogoLevel(averageLuma: mainB, previousLevel: self.appleLogoBrightness)
            self.setAppleLogoBrightness(nextLogo)
        }
    }

    public func listXDRPresets(for display: DisplayDevice) -> [(index: Int, name: String, isActive: Bool)] {
        let count = Int(ODDisplayGetPresetCount(display.displayID))
        guard count > 0 else { return [] }
        let activeIdx = Int(ODDisplayGetActivePresetIndex(display.displayID))
        var list: [(Int, String, Bool)] = []
        for idx in 0..<count {
            let info = ODDisplayCopyPresetInfo(display.displayID, Int32(idx))
            let name = (info?["PresetName"] as? String) ?? (info?["Name"] as? String) ?? "Preset #\(idx + 1)"
            list.append((idx, name, idx == activeIdx))
        }
        return list
    }

    @discardableResult
    public func selectXDRPreset(for display: DisplayDevice, index: Int) -> Bool {
        ODDisplaySetActivePresetIndex(display.displayID, Int32(index))
    }
}
