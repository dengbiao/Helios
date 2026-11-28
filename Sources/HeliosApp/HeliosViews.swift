import SwiftUI
import AppKit
import UniformTypeIdentifiers
import HeliosKit

// MARK: - Intrinsic Height Preference Key for Top-Anchored Smooth Resize

private struct PopoverContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - 1. Floating Control-Center Menu Bar Panel View

private enum PopoverSubmenuRoute: Equatable {
    case scenesAndKVM(DisplayDevice)
    case displayModes(DisplayDevice)
    case refreshRates(DisplayDevice)
    case colorModes(DisplayDevice)
    case streaming(DisplayDevice)
    case pip(DisplayDevice)
    case rotation(DisplayDevice)
    case imageAdjustments(DisplayDevice)
    case deviceAndEQ(DisplayDevice)
    case inputSources(DisplayDevice)
    case colorProfiles(DisplayDevice)
    case protectionAndLayout(DisplayDevice)
    case moreAppMenu
}

public struct HeliosMenuBarPopoverView: View {
    @ObservedObject var coordinator: HeliosCoordinator
    @ObservedObject var topology: DisplayTopologyManager
    @ObservedObject var brightnessEngine: BrightnessAndAppleEngine
    @ObservedObject var audioManager: SoftwareAudioManager
    @ObservedObject var colorManager: ColorAndFilterManager
    @ObservedObject var layoutEngine: AdaptiveLayoutEngine
    @ObservedObject var groupEngine: DisplayGroupEngine
    @ObservedObject var virtualManager: VirtualScreenManager

    let onOpenDashboard: () -> Void
    var onPreferredHeightChange: ((CGFloat) -> Void)?
    var registerEscapeHandler: ((@escaping () -> Bool) -> Void)?

    @State private var activeSubmenu: PopoverSubmenuRoute? = nil
    @State private var errorBanner: String? = nil
    @State private var pendingPowerOffUUID: String? = nil
    /// Tracks live preview index while user is actively dragging a display's resolution slider (commits ONLY on release!)
    @State private var draggingResNormalizedByUUID: [String: Double] = [:]

    public init(
        coordinator: HeliosCoordinator,
        onOpenDashboard: @escaping () -> Void,
        onPreferredHeightChange: ((CGFloat) -> Void)? = nil,
        registerEscapeHandler: ((@escaping () -> Bool) -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.topology = coordinator.topology
        self.brightnessEngine = coordinator.brightnessEngine
        self.audioManager = coordinator.audioManager
        self.colorManager = coordinator.colorManager
        self.layoutEngine = coordinator.layoutEngine
        self.groupEngine = coordinator.groupEngine
        self.virtualManager = coordinator.virtualManager
        self.onOpenDashboard = onOpenDashboard
        self.onPreferredHeightChange = onPreferredHeightChange
        self.registerEscapeHandler = registerEscapeHandler
    }

    private var visibleDisplays: [DisplayDevice] {
        let filtered = topology.displays.filter { !coordinator.hiddenInMenuUUIDs.contains($0.uuid) }
        return filtered.isEmpty ? topology.displays : filtered
    }

    private var onlineDisplays: [DisplayDevice] {
        // Put Main display first for predictable top-down hierarchy
        visibleDisplays.filter(\.isOnline).sorted { a, b in
            if a.isMain != b.isMain { return a.isMain }
            return a.tagID < b.tagID
        }
    }

    private var disconnectedDisplays: [DisplayDevice] {
        visibleDisplays.filter { !$0.isOnline }
    }

    public var body: some View {
        VStack(spacing: 10) {
            if let route = activeSubmenu {
                submenuPanel(for: route)
            } else {
                mainVerticalPanel
            }

            footerBar
        }
        .padding(12)
        .frame(width: 328)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.26), lineWidth: 0.8)
        )
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: PopoverContentHeightKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(PopoverContentHeightKey.self) { h in
            onPreferredHeightChange?(h)
        }
        .onAppear {
            registerEscapeHandler? {
                if activeSubmenu != nil {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        activeSubmenu = nil
                    }
                    return true
                }
                return false
            }
        }
    }

    // MARK: Main Vertical Panel (Supports Multi-Display + Per-Display Independent Collapse!)

    private var mainVerticalPanel: some View {
        VStack(spacing: 10) {
            if let err = errorBanner {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.caption2)
                        .lineLimit(2)
                    Spacer()
                    Button { errorBanner = nil } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
                .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            // Online Display Section(s) — Each online screen has its own Header + Sliders + Independent Collapse/Expand Pill!
            ForEach(onlineDisplays) { dev in
                onlineDisplaySection(for: dev)
            }

            // Disconnected / Clamshell Displays Section ("💻 内建显示屏 [ ⚪️ ]")
            if !disconnectedDisplays.isEmpty {
                VStack(spacing: 6) {
                    ForEach(disconnectedDisplays) { offline in
                        disconnectedDisplayCard(for: offline)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func onlineDisplaySection(for dev: DisplayDevice) -> some View {
        let isCollapsed = coordinator.isDisplayCollapsedInMenu(dev.uuid)

        VStack(spacing: 10) {
            // 1. Top Elevated Display Pill Header
            topDisplayHeaderCard(for: dev)

            // Undo Resolution Banner (Appears when user just switched resolution so accidental bad modes are 1-click reversible!)
            if let undoInfo = coordinator.lastUndoableModeByUUID[dev.uuid] {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .foregroundStyle(.blue)
                    Text("已切换分辨率")
                        .font(.caption2.weight(.medium))
                    Spacer()
                    Button("恢复 \(undoInfo.label.components(separatedBy: " ").first ?? "原模式")") {
                        coordinator.undoLastModeChange(for: dev)
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)

                    Button {
                        coordinator.lastUndoableModeByUUID.removeValue(forKey: dev.uuid)
                    } label: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("确认保留当前分辨率")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
            }

            // 2. Sliders (Compact: Brightness + Resolution | Expanded: Brightness + Volume + Resolution)
            slidersSection(for: dev, isCompact: isCollapsed)

            // 3. Expanded Details: Submenu List (with right-side current state summaries!) + Circular Quick Toggles
            if !isCollapsed {
                let curModeLabel = dev.currentMode.map { "\($0.width)×\($0.height)" }
                let curRemap = colorManager.remapModeByUUID[dev.uuid] ?? .standard
                let remapLabel: String? = (curRemap == .standard) ? nil : (curRemap == .grayscale ? "墨水灰度" : "反色")

                VStack(spacing: 1) {
                    submenuRow(icon: "sparkles.rectangle.stack", title: "工作区场景与 KVM", badge: "\(coordinator.kvmPresets.count)", route: .scenesAndKVM(dev))
                    submenuRow(icon: "display", title: "显示模式", badge: curModeLabel, route: .displayModes(dev))
                    submenuRow(icon: "waveform.path", title: "刷新率", badge: String(format: "%.0fHz", dev.currentMode?.refreshRate ?? 60), route: .refreshRates(dev))
                    submenuRow(icon: "swatchpalette", title: "色彩模式", badge: remapLabel, route: .colorModes(dev))
                    submenuRow(icon: "play.rectangle.on.rectangle", title: "屏幕串流", route: .streaming(dev))
                    submenuRow(icon: "pip", title: "画中画", route: .pip(dev))
                    submenuRow(icon: "rotate.right", title: "屏幕旋转", badge: dev.rotation == 0 ? nil : "\(dev.rotation)°", route: .rotation(dev))
                    submenuRow(icon: "slider.horizontal.below.rectangle", title: "图像调整与 3D LUT", route: .imageAdjustments(dev))
                    submenuRow(icon: "slider.vertical.3", title: "设备控制与均衡器", route: .deviceAndEQ(dev))
                    submenuRow(icon: "cable.connector.horizontal", title: "输入源", route: .inputSources(dev))
                    submenuRow(icon: "paintpalette", title: "颜色描述文件", route: .colorProfiles(dev))
                    submenuRow(icon: "shield.lefthalf.filled", title: "配置保护与管理", route: .protectionAndLayout(dev))
                }
                .padding(.vertical, 2)

                VStack(spacing: 6) {
                    let isHiDPI = dev.currentMode?.isHiDPI ?? false
                    circularToggleRow(icon: "sparkles", title: "高分辨率 (HiDPI)", isActive: isHiDPI) {
                        try? topology.selectMode(for: dev, hiDPI: !isHiDPI)
                    }
                    circularToggleRow(icon: "m.circle", title: "设为主显示屏", isActive: dev.isMain) {
                        if !dev.isMain { try? topology.setMain(for: dev) }
                    }
                    if dev.supportsHDR {
                        circularToggleRow(icon: "square.3.layers.3d", title: "启用 HDR 模式", isActive: dev.isHDREnabled) {
                            try? topology.setHDR(for: dev, enabled: !dev.isHDREnabled)
                        }
                    }
                    let isXDR = brightnessEngine.xdrUpscalingEnabledByUUID[dev.uuid] ?? false
                    circularToggleRow(icon: "sun.max.trianglebadge.exclamationmark", title: "XDR 激发提亮", isActive: isXDR) {
                        brightnessEngine.setXDRBrightnessUpscaling(for: dev, enabled: !isXDR)
                    }
                }
                .padding(.top, 2)
            }

            // 4. Per-Display Expand / Collapse Capsule Pill Button (NEVER closes the panel!)
            CollapseChevronPillButton(isCompact: isCollapsed) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    coordinator.toggleDisplayCollapsedInMenu(dev.uuid)
                }
                coordinator.saveConfig()
            }
        }
    }

    // MARK: Top Display Pill Header

    private func topDisplayHeaderCard(for dev: DisplayDevice) -> some View {
        HStack(spacing: 8) {
            Image(systemName: dev.kind == .builtIn ? "laptopcomputer" : "display")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary)

            Text(dev.name)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)

            if dev.isMain {
                Text("M")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 17, height: 17)
                    .background(Color.secondary.opacity(0.65), in: Circle())
                    .help("当前主显示屏")
            }

            Spacer()

            if topology.canSafelyDisconnect(dev) {
                Toggle("", isOn: Binding(
                    get: { dev.isOnline },
                    set: { newValue in
                        do {
                            try topology.setConnected(selector: dev.uuid, connected: newValue)
                        } catch {
                            errorBanner = error.localizedDescription
                        }
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .help("软断开此显示屏")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.95), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8))
    }

    // MARK: Smooth 120fps Sliders + Commit-on-Release Resolution Slider

    private func slidersSection(for dev: DisplayDevice, isCompact: Bool) -> some View {
        let curB = brightnessEngine.readBrightness(for: dev)
        let customRange = coordinator.customNitsRangeByUUID[dev.uuid]
        let minNits = customRange?.first ?? dev.minNominalNits
        let maxNits = (customRange?.count ?? 0) > 1 ? customRange![1] : dev.maxNominalNits
        let curNits = Int((minNits + pow(min(1.0, max(0.0, curB)), 2.2) * max(1.0, maxNits - minNits)).rounded())
        let audioSt = audioManager.state(for: dev.uuid)

        let hidpiPool = dev.availableModes.filter { $0.isHiDPI == (dev.currentMode?.isHiDPI ?? true) }
        let uniqueWidthModes: [DisplayModeItem] = {
            var byWidth: [Int: DisplayModeItem] = [:]
            for m in (hidpiPool.isEmpty ? dev.availableModes : hidpiPool) {
                if let existing = byWidth[m.width] {
                    if m.refreshRate > existing.refreshRate { byWidth[m.width] = m }
                } else {
                    byWidth[m.width] = m
                }
            }
            return byWidth.values.sorted { $0.width < $1.width }
        }()
        let curModeIdx = uniqueWidthModes.firstIndex(where: { $0.width == dev.currentMode?.width }) ?? max(0, uniqueWidthModes.count / 2)

        return VStack(spacing: 10) {
            // 1. Brightness (Coalesced async DDC for 0ms UI latency!)
            VStack(spacing: 4) {
                HStack {
                    Text("亮度 (组合)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    let pctStr = "\(Int((curB * 100).rounded()))%"
                    Text(verbatim: coordinator.showNitsInMenu ? "\(pctStr) · \(curNits) nits" : pctStr)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                ControlCenterPillSlider(
                    value: Binding(
                        get: { curB },
                        set: { newVal in
                            brightnessEngine.setBrightness(
                                for: dev,
                                value: newVal,
                                ddc: coordinator.ddc,
                                colorManager: colorManager,
                                groupEngine: groupEngine,
                                topology: topology,
                                asyncHardware: true
                            )
                        }
                    ),
                    range: 0.0...1.0,
                    leadingIcon: curB < 0.35 ? "sun.min.fill" : "sun.max.fill",
                    onLeadingIconTap: {
                        // Quick toggle between dimmed (20%) and comfortable bright (80%)
                        let target = curB < 0.25 ? 0.80 : 0.15
                        brightnessEngine.setBrightness(
                            for: dev,
                            value: target,
                            ddc: coordinator.ddc,
                            colorManager: colorManager,
                            groupEngine: groupEngine,
                            topology: topology,
                            asyncHardware: true
                        )
                    }
                )
            }

            // 2. Volume (Shown when Expanded)
            if !isCompact {
                VStack(spacing: 4) {
                    HStack {
                        Text(audioSt.useDriverlessSoftwareTap ? "音量 (免驱软件)" : "音量 (硬件)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(audioSt.isMuted ? "静音" : "\(Int((audioSt.volume * 100).rounded()))%")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    ControlCenterPillSlider(
                        value: Binding(
                            get: { audioSt.isMuted ? 0.0 : min(1.0, audioSt.volume) },
                            set: {
                                audioManager.setVolume(for: dev, volume: $0, ddc: coordinator.ddc, cec: coordinator.cec, asyncHardware: true)
                            }
                        ),
                        range: 0.0...1.0,
                        leadingIcon: audioSt.isMuted || audioSt.volume < 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        onLeadingIconTap: {
                            audioManager.setMuted(for: dev, muted: !audioSt.isMuted, ddc: coordinator.ddc, cec: coordinator.cec)
                        }
                    )
                }
            }

            // 3. Resolution Scale Slider (Live Preview during Drag -> Commits ONLY on Mouse Release!)
            if uniqueWidthModes.count > 1, let curMode = dev.currentMode {
                let maxNativePx = Double(dev.availableModes.first(where: \.isNative)?.pixelWidth ?? dev.availableModes.map(\.pixelWidth).max() ?? (curMode.width * 2))
                let defaultLogicalW = max(1.0, maxNativePx >= 3000 ? (maxNativePx / 2.0) : maxNativePx)
                let restingNorm = Double(uniqueWidthModes.count - 1 - curModeIdx) / Double(max(1, uniqueWidthModes.count - 1))
                let activeNorm = draggingResNormalizedByUUID[dev.uuid] ?? restingNorm
                let previewIdx = min(uniqueWidthModes.count - 1, max(0, Int(((1.0 - activeNorm) * Double(uniqueWidthModes.count - 1)).rounded())))
                let previewMode = uniqueWidthModes[previewIdx]
                let isDraggingPreview = (draggingResNormalizedByUUID[dev.uuid] != nil && previewMode.modeNumber != curMode.modeNumber)
                let shownMode = isDraggingPreview ? previewMode : curMode
                let scalePct = Int(((Double(shownMode.width) / defaultLogicalW) * 100.0).rounded())

                VStack(spacing: 4) {
                    HStack {
                        Text(isDraggingPreview ? "松手切换分辨率" : "分辨率")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isDraggingPreview ? Color.accentColor : Color.secondary)
                        Spacer()
                        Text(verbatim: "\(shownMode.width) × \(shownMode.height) · \(scalePct)%")
                            .font(.system(size: 11.5, weight: isDraggingPreview ? .bold : .medium, design: .monospaced))
                            .foregroundStyle(isDraggingPreview ? Color.accentColor : Color.secondary)
                    }
                    ControlCenterPillSlider(
                        value: Binding(
                            get: { activeNorm },
                            set: { draggingResNormalizedByUUID[dev.uuid] = $0 }
                        ),
                        range: 0.0...1.0,
                        leadingIcon: "arrow.up.left.and.arrow.down.right.square",
                        stepTickCount: uniqueWidthModes.count,
                        onDragCompleted: { finalNorm in
                            draggingResNormalizedByUUID.removeValue(forKey: dev.uuid)
                            let finalIdx = min(uniqueWidthModes.count - 1, max(0, Int(((1.0 - finalNorm) * Double(uniqueWidthModes.count - 1)).rounded())))
                            let chosen = uniqueWidthModes[finalIdx]
                            try? coordinator.changeDisplayModeWithUndo(for: dev, to: chosen)
                        }
                    )
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private func submenuRow(icon: String, title: String, badge: String? = nil, route: PopoverSubmenuRoute) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                activeSubmenu = route
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, alignment: .center)
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                Spacer()
                if let badge = badge {
                    Text(badge)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, coordinator.touchFriendlyMenu ? 8 : 5.5)
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(HoverRowButtonStyle())
    }

    private func circularToggleRow(icon: String, title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(isActive ? Color.accentColor : Color.primary.opacity(0.10))
                        .frame(width: 26, height: 26)
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isActive ? Color.white : Color.secondary)
                }
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func disconnectedDisplayCard(for dev: DisplayDevice) -> some View {
        HStack(spacing: 9) {
            Image(systemName: dev.kind == .builtIn ? "laptopcomputer" : "display")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)

            Text(dev.name)
                .font(.system(size: 13, weight: .medium))

            Spacer()

            Toggle("", isOn: Binding(
                get: { dev.isOnline },
                set: { wantConnect in
                    do {
                        try topology.setConnected(selector: dev.uuid, connected: wantConnect)
                    } catch {
                        errorBanner = error.localizedDescription
                    }
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.95), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8))
    }

    // MARK: Inline Submenu Panel (Stays Smoothly Inside Same Floating Panel!)

    private func submenuPanel(for route: PopoverSubmenuRoute) -> some View {
        let backTitle: String = {
            switch route {
            case .moreAppMenu: return "返回主菜单"
            case .scenesAndKVM(let d), .displayModes(let d), .refreshRates(let d),
                 .colorModes(let d), .streaming(let d), .pip(let d), .rotation(let d),
                 .imageAdjustments(let d), .deviceAndEQ(let d), .inputSources(let d),
                 .colorProfiles(let d), .protectionAndLayout(let d):
                return "返回 \(d.name)"
            }
        }()

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    activeSubmenu = nil
                    pendingPowerOffUUID = nil
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                    Text(backTitle).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("ESC")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.95), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    switch route {
                    case .moreAppMenu:
                        submenuActionItem(icon: "bolt.horizontal.circle", title: "恢复点亮全部屏幕") {
                            topology.connectAllDisplays()
                            activeSubmenu = nil
                        }
                        submenuActionItem(icon: "laptopcomputer.slash", title: "仅保留主屏幕 (其余开盖息屏)") {
                            try? topology.disconnectAllButMain()
                            activeSubmenu = nil
                        }
                        Divider().padding(.vertical, 4)
                        HStack(spacing: 6) {
                            compactSystemPill(title: "夜览", icon: "moon.stars.fill", isOn: brightnessEngine.nightShiftEnabled) {
                                brightnessEngine.setNightShift(enabled: !brightnessEngine.nightShiftEnabled)
                            }
                            compactSystemPill(title: "原彩", icon: "sparkles", isOn: brightnessEngine.trueToneEnabled) {
                                brightnessEngine.setTrueTone(enabled: !brightnessEngine.trueToneEnabled)
                            }
                            compactSystemPill(title: "深色", icon: "circle.lefthalf.filled", isOn: brightnessEngine.darkModeEnabled) {
                                brightnessEngine.setDarkMode(enabled: !brightnessEngine.darkModeEnabled)
                            }
                        }
                        Divider().padding(.vertical, 4)
                        submenuActionItem(icon: "gearshape", title: "打开 Helios 设置主面板...") {
                            onOpenDashboard()
                        }
                        submenuActionItem(icon: "power", title: "退出 Helios") {
                            coordinator.saveConfig()
                            NSApp.terminate(nil)
                        }

                    case .scenesAndKVM:
                        ForEach(coordinator.kvmPresets) { preset in
                            submenuActionItem(icon: preset.iconSymbol, title: preset.name) {
                                coordinator.applyKVMScene(preset)
                                activeSubmenu = nil
                            }
                        }
                        Divider().padding(.vertical, 4)
                        HStack(spacing: 6) {
                            compactSystemPill(title: "夜览", icon: "moon.stars.fill", isOn: brightnessEngine.nightShiftEnabled) {
                                brightnessEngine.setNightShift(enabled: !brightnessEngine.nightShiftEnabled)
                            }
                            compactSystemPill(title: "原彩", icon: "sparkles", isOn: brightnessEngine.trueToneEnabled) {
                                brightnessEngine.setTrueTone(enabled: !brightnessEngine.trueToneEnabled)
                            }
                            compactSystemPill(title: "深色", icon: "circle.lefthalf.filled", isOn: brightnessEngine.darkModeEnabled) {
                                brightnessEngine.setDarkMode(enabled: !brightnessEngine.darkModeEnabled)
                            }
                        }

                    case .displayModes(let d):
                        let freshDev = topology.resolveDisplay(uuid: d.uuid) ?? d
                        ForEach(freshDev.availableModes.prefix(30)) { m in
                            submenuActionItem(
                                icon: m.isHiDPI ? "sparkles" : "display",
                                title: m.formattedLabel,
                                checked: m.modeNumber == freshDev.currentMode?.modeNumber
                            ) {
                                try? coordinator.changeDisplayModeWithUndo(for: freshDev, to: m)
                            }
                        }

                    case .refreshRates(let d):
                        let freshDev = topology.resolveDisplay(uuid: d.uuid) ?? d
                        let matching = freshDev.availableModes.filter {
                            $0.width == freshDev.currentMode?.width &&
                            $0.height == freshDev.currentMode?.height &&
                            $0.isHiDPI == freshDev.currentMode?.isHiDPI
                        }
                        ForEach(matching.isEmpty ? Array(freshDev.availableModes.prefix(10)) : matching) { m in
                            submenuActionItem(
                                icon: "waveform.path",
                                title: m.formattedLabel,
                                checked: m.modeNumber == freshDev.currentMode?.modeNumber
                            ) {
                                try? coordinator.changeDisplayModeWithUndo(for: freshDev, to: m)
                            }
                        }

                    case .colorModes(let dev):
                        let curRemap = colorManager.remapModeByUUID[dev.uuid] ?? .standard
                        submenuActionItem(icon: "circle.hexagongrid.fill", title: "标准全彩模式", checked: curRemap == .standard) {
                            colorManager.setFramebufferRemap(for: dev, mode: .standard)
                        }
                        submenuActionItem(icon: "book.pages", title: "电子墨水硬件灰度模式", checked: curRemap == .grayscale) {
                            colorManager.setFramebufferRemap(for: dev, mode: .grayscale)
                        }
                        submenuActionItem(icon: "circle.lefthalf.striped.horizontal.inverse", title: "硬件反色模式", checked: curRemap == .inverted) {
                            colorManager.setFramebufferRemap(for: dev, mode: .inverted)
                        }
                        Divider().padding(.vertical, 4)
                        let ditherOn = colorManager.isGPUDitheringEnabled(for: dev)
                        submenuActionItem(icon: "eye", title: ditherOn ? "关闭 Apple GPU 像素抖动" : "开启 Apple GPU 像素抖动", checked: !ditherOn) {
                            colorManager.setGPUDithering(for: dev, enabled: !ditherOn)
                        }

                    case .streaming:
                        submenuActionItem(icon: "rectangle.dashed.badge.record", title: "新建 4K HiDPI 虚拟屏幕") {
                            let v = VirtualScreenDefinition(name: "Helios 4K Virtual", aspectWidth: 16, aspectHeight: 9, hiDPI: true)
                            _ = try? virtualManager.createVirtualScreen(v, connectImmediately: true)
                            topology.refresh()
                        }
                        submenuActionItem(icon: "ipad.landscape", title: "一键启动竖屏 iPad 随航流") {
                            Task {
                                _ = try? await coordinator.streamManager.setupPortraitSidecarWorkflow(virtualManager: virtualManager)
                                topology.refresh()
                            }
                        }
                        if !virtualManager.definitions.isEmpty {
                            submenuActionItem(icon: "trash", title: "销毁所有虚拟屏幕 (\(virtualManager.definitions.count))") {
                                virtualManager.discardAll(topology: topology)
                            }
                        }

                    case .pip(let dev):
                        submenuActionItem(icon: "pip.enter", title: "启动当前屏幕悬浮画中画") {
                            Task {
                                let cfg = StreamSessionConfig(specifierID: 1, title: "\(dev.name) 画中画", sourceKind: .display, sourceDisplayID: dev.displayID)
                                try? await coordinator.streamManager.startStream(cfg)
                            }
                        }
                        submenuActionItem(icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", title: "启动提词器水平镜像画中画") {
                            Task {
                                let cfg = StreamSessionConfig(specifierID: 2, title: "提词器镜像", sourceKind: .display, sourceDisplayID: dev.displayID, flipHorizontal: true)
                                try? await coordinator.streamManager.startStream(cfg)
                            }
                        }
                        submenuActionItem(icon: "pip.exit", title: "关闭全部画中画窗口") {
                            coordinator.streamManager.stopAllStreams()
                        }

                    case .rotation(let d):
                        let freshDev = topology.resolveDisplay(uuid: d.uuid) ?? d
                        ForEach([0, 90, 180, 270], id: \.self) { deg in
                            submenuActionItem(icon: "rotate.right", title: deg == 0 ? "0° (标准横屏)" : "\(deg)° 旋转", checked: freshDev.rotation == deg) {
                                try? topology.setRotation(for: freshDev, degrees: deg)
                            }
                        }

                    case .imageAdjustments(let dev):
                        submenuActionItem(icon: "wand.and.stars", title: "打开 ICC 色彩精修与 3D LUT 设置...") { onOpenDashboard() }
                        submenuActionItem(icon: "arrow.counterclockwise", title: "重置软件色彩与 Gamma 调整") { colorManager.resetColorAdjustments(for: dev) }

                    case .deviceAndEQ(let dev):
                        let eq = audioManager.state(for: dev.uuid)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("免驱软件音频三段均衡器").font(.caption.bold()).foregroundStyle(.secondary)
                            HStack { Text("低频").font(.caption2).frame(width: 34); Slider(value: Binding(get: { eq.bassGainDB }, set: { audioManager.setEqualizer(for: dev, bassDB: $0, midDB: eq.midGainDB, trebleDB: eq.trebleGainDB) }), in: -12...12) }
                            HStack { Text("中频").font(.caption2).frame(width: 34); Slider(value: Binding(get: { eq.midGainDB }, set: { audioManager.setEqualizer(for: dev, bassDB: eq.bassGainDB, midDB: $0, trebleDB: eq.trebleGainDB) }), in: -12...12) }
                            HStack { Text("高频").font(.caption2).frame(width: 34); Slider(value: Binding(get: { eq.trebleGainDB }, set: { audioManager.setEqualizer(for: dev, bassDB: eq.bassGainDB, midDB: eq.midGainDB, trebleDB: $0) }), in: -12...12) }
                        }
                        .padding(6)
                        Divider()
                        submenuActionItem(icon: "bolt.trianglebadge.exclamationmark", title: "软复位 VMM7100 HDMI 转换芯片") {
                            _ = coordinator.diagnostics.resetVMM7100Adapter(for: dev)
                        }
                        // Two-step confirmation for hardware power-off to prevent accidental black screen!
                        let confirmingOff = (pendingPowerOffUUID == dev.uuid)
                        submenuActionItem(
                            icon: confirmingOff ? "exclamationmark.triangle.fill" : "power",
                            title: confirmingOff ? "再次点击确认关闭显示器硬件电源" : "发送 DDC 硬件待机关屏指令"
                        ) {
                            if confirmingOff {
                                _ = coordinator.ddc.powerOffDisplay(displayID: dev.displayID)
                                pendingPowerOffUUID = nil
                            } else {
                                pendingPowerOffUUID = dev.uuid
                            }
                        }

                    case .inputSources(let dev):
                        submenuActionItem(icon: "cable.connector", title: "切换至 USB-C (DDC 0x1B)") { _ = coordinator.ddc.switchInputSource(displayID: dev.displayID, inputValue: 0x1B) }
                        submenuActionItem(icon: "cable.connector", title: "切换至 DisplayPort 1 (DDC 0x0F)") { _ = coordinator.ddc.switchInputSource(displayID: dev.displayID, inputValue: 0x0F) }
                        submenuActionItem(icon: "cable.connector", title: "切换至 HDMI 1 (DDC 0x11)") { _ = coordinator.ddc.switchInputSource(displayID: dev.displayID, inputValue: 0x11) }
                        submenuActionItem(icon: "cable.connector", title: "切换至 HDMI 2 (DDC 0x12)") { _ = coordinator.ddc.switchInputSource(displayID: dev.displayID, inputValue: 0x12) }
                        Divider().padding(.vertical, 4)
                        submenuActionItem(icon: "tv", title: "HDMI-CEC 唤醒电视并切至 Mac") { _ = coordinator.cec.sendCEC(displayID: dev.displayID, action: .activeSource(physicalAddressHi: 0x10, physicalAddressLo: 0x00)) }
                        submenuActionItem(icon: "moon.zzz", title: "HDMI-CEC 电视待机") { _ = coordinator.cec.sendCEC(displayID: dev.displayID, action: .standby) }

                    case .colorProfiles(let dev):
                        submenuActionItem(icon: "arrow.uturn.backward", title: "恢复出厂默认 ICC 描述文件") {
                            colorManager.iccEngine.resetProfileToFactory(displayUUID: dev.uuid)
                        }
                        let urls = colorManager.iccEngine.listInstalledProfileURLs().prefix(15)
                        ForEach(Array(urls), id: \.path) { url in
                            submenuActionItem(icon: "doc.badge.gearshape", title: url.deletingPathExtension().lastPathComponent) {
                                _ = colorManager.iccEngine.applyProfile(url: url, to: dev.uuid)
                            }
                        }

                    case .protectionAndLayout(let d):
                        let freshDev = topology.resolveDisplay(uuid: d.uuid) ?? d
                        let isLocked = layoutEngine.protectionRules[freshDev.uuid]?.hasAnyProtection ?? false
                        submenuActionItem(icon: "lock.shield", title: "锁定当前分辨率与刷新率防篡改", checked: isLocked) {
                            layoutEngine.setProtectionAll(for: freshDev, enabled: !isLocked)
                            coordinator.saveConfig()
                        }
                        submenuActionItem(icon: "viewfinder.circle", title: "屏幕闪烁视觉识别") {
                            coordinator.flashVisualIdentification(for: freshDev)
                        }
                        submenuActionItem(icon: "gearshape.2", title: "打开显示器详细设置面板...") {
                            onOpenDashboard()
                        }
                    }
                }
            }
            .frame(maxHeight: 340)
        }
    }

    private func submenuActionItem(icon: String, title: String, checked: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                Spacer()
                if checked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(HoverRowButtonStyle())
    }

    private func compactSystemPill(title: String, icon: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.caption2)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(isOn ? Color.accentColor : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            .foregroundStyle(isOn ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: Bottom Footer Bar (Inline ••• Toggle — Never Steals Window Focus!)

    private var footerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "sun.max.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                Text("Helios · \(onlineDisplays.count)/\(topology.displays.count) 台点亮")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06), in: Capsule())

            Spacer()

            Button(action: onOpenDashboard) {
                Image(systemName: "gearshape")
                    .font(.system(size: 12.5, weight: .medium))
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.07), in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("打开设置面板")

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    activeSubmenu = (activeSubmenu == .moreAppMenu) ? nil : .moreAppMenu
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(activeSubmenu == .moreAppMenu ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.07), in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("快捷全局操作与退出")
        }
        .padding(.top, 2)
    }
}

/// Capsule Chevron Pill Button matching Fig 1 (`v` collapsed) & Fig 2 (`^` expanded)
private struct CollapseChevronPillButton: View {
    let isCompact: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isCompact ? "chevron.down" : "chevron.up")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.primary.opacity(0.75))
                .frame(width: 54, height: 20)
                .background(
                    Capsule()
                        .fill(isHovered ? Color.primary.opacity(0.12) : Color.primary.opacity(0.045))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .onHover { isHovered = $0 }
        .help(isCompact ? "展开完整控制项" : "收起高级控制项")
    }
}

private struct ControlCenterPillSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let leadingIcon: String
    var stepTickCount: Int = 0
    var onLeadingIconTap: (() -> Void)? = nil
    var onDragCompleted: ((Double) -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let tap = onLeadingIconTap {
                Button(action: tap) {
                    Image(systemName: leadingIcon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Image(systemName: leadingIcon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 22)
            }

            GeometryReader { geo in
                let span = max(0.0001, range.upperBound - range.lowerBound)
                let progress = CGFloat(min(1.0, max(0.0, (value - range.lowerBound) / span)))
                let thumbSize: CGFloat = 20
                let usableWidth = max(1, geo.size.width - thumbSize)
                let thumbX = progress * usableWidth

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                        .frame(height: 8)

                    if stepTickCount > 2 && stepTickCount <= 16 {
                        HStack(spacing: 0) {
                            ForEach(0..<stepTickCount, id: \.self) { idx in
                                Circle()
                                    .fill(Color.primary.opacity(0.18))
                                    .frame(width: 3, height: 3)
                                if idx < stepTickCount - 1 {
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                        .padding(.horizontal, thumbSize * 0.5)
                    }

                    Capsule()
                        .fill(Color.white.opacity(0.95))
                        .shadow(color: .black.opacity(0.08), radius: 1, y: 0.5)
                        .frame(width: thumbX + thumbSize * 0.5, height: 8)

                    Circle()
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.20), radius: 2.5, y: 1)
                        .frame(width: thumbSize, height: thumbSize)
                        .offset(x: thumbX)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let clampedX = min(usableWidth, max(0, drag.location.x - thumbSize * 0.5))
                            let norm = Double(clampedX / usableWidth)
                            value = range.lowerBound + norm * span
                        }
                        .onEnded { drag in
                            let clampedX = min(usableWidth, max(0, drag.location.x - thumbSize * 0.5))
                            let norm = Double(clampedX / usableWidth)
                            let finalVal = range.lowerBound + norm * span
                            value = finalVal
                            onDragCompleted?(finalVal)
                        }
                )
            }
            .frame(height: 22)
        }
    }
}

private struct HoverRowButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(configuration.isPressed ? Color.primary.opacity(0.14) : (isHovered ? Color.primary.opacity(0.07) : Color.clear))
            )
            .onHover { isHovered = $0 }
    }
}

// MARK: - 2. Modern macOS Settings Window (Fig 3 Floating Sidebar + Active Pointer Device Strip + Complete Controls)

public enum SettingsSidebarCategory: String, CaseIterable, Identifiable {
    case displays = "显示器"
    case groups = "显示组"
    case app = "应用程序"
    case menu = "菜单"
    case keyboard = "键盘"
    case colorAndDiag = "色彩与诊断"
    case about = "关于"

    public var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .displays: return "display.2"
        case .groups: return "rectangle.3.group"
        case .app: return "switch.2"
        case .menu: return "menucard"
        case .keyboard: return "keyboard"
        case .colorAndDiag: return "camera.filters"
        case .about: return "tag"
        }
    }
}

public struct HeliosDashboardWindowView: View {
    @ObservedObject var coordinator: HeliosCoordinator
    @ObservedObject var topology: DisplayTopologyManager
    @ObservedObject var layoutEngine: AdaptiveLayoutEngine
    @ObservedObject var groupEngine: DisplayGroupEngine
    @ObservedObject var virtualManager: VirtualScreenManager
    @ObservedObject var osdManager: OSDAndMediaKeysManager
    @ObservedObject var audioManager: SoftwareAudioManager
    @ObservedObject var brightnessEngine: BrightnessAndAppleEngine
    @ObservedObject var logger = ConsoleLogger.shared

    @State private var selectedCategory: SettingsSidebarCategory = .displays
    @State private var selectedDeviceTab: String = ""
    @State private var showMoreInfoSheet: Bool = false
    @State private var showNitsRangeEditor: Bool = false
    @State private var showAdvancedDrawer: Bool = false

    @State private var newPresetName: String = ""
    @State private var newHookCommand: String = ""
    @State private var newHookEvent: DisplayLifecycleEvent = .onConnect

    @State private var diagnosticOutput: String = "点击上方按钮查看 EDID / DPCD / DSC / CEC 报告..."
    @State private var cliCommandInput: String = "get -identifiers"
    @State private var lutStatusMessage: String = ""
    @State private var retouchSaturation: Double = 1.0
    @State private var retouchContrast: Double = 1.0
    @State private var retouchGamma: Double = 1.0
    @State private var retouchKelvin: Double = 6500
    @State private var sharpenAmount: Double = 0.0

    public init(coordinator: HeliosCoordinator) {
        self.coordinator = coordinator
        self.topology = coordinator.topology
        self.layoutEngine = coordinator.layoutEngine
        self.groupEngine = coordinator.groupEngine
        self.virtualManager = coordinator.virtualManager
        self.osdManager = coordinator.osdManager
        self.audioManager = coordinator.audioManager
        self.brightnessEngine = coordinator.brightnessEngine
    }

    private var selectedDevice: DisplayDevice? {
        topology.resolveDisplay(uuid: selectedDeviceTab)
            ?? topology.displays.first(where: \.isOnline)
            ?? topology.displays.first
    }

    public var body: some View {
        HStack(spacing: 0) {
            floatingSidebar
                .padding(.leading, 12)
                .padding(.vertical, 12)

            VStack(spacing: 0) {
                switch selectedCategory {
                case .displays:
                    displaysCategoryPane
                case .groups:
                    groupsCategoryPane
                case .app:
                    appAndKVMCategoryPane
                case .menu:
                    menuSettingsCategoryPane
                case .keyboard:
                    keyboardAndOSDCategoryPane
                case .colorAndDiag:
                    colorAndDiagnosticsCategoryPane
                case .about:
                    aboutCategoryPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if selectedDeviceTab.isEmpty {
                selectedDeviceTab = topology.displays.first(where: \.isOnline)?.uuid
                    ?? topology.displays.first?.uuid
                    ?? "OVERVIEW"
            }
        }
    }

    private var floatingSidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer().frame(height: 30)

            ForEach(SettingsSidebarCategory.allCases) { cat in
                let isSelected = (selectedCategory == cat)
                Button {
                    selectedCategory = cat
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: cat.symbolName)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.blue)
                            .frame(width: 22)
                        Text(cat.rawValue)
                            .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 9)
                            .fill(isSelected ? Color.primary.opacity(0.09) : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
            }

            Spacer()

            VStack(spacing: 10) {
                HStack {
                    Text("显示帮助")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { coordinator.showInlineHelp },
                        set: { coordinator.showInlineHelp = $0; coordinator.saveConfig() }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                }
                .padding(.horizontal, 12)

                Divider()

                VStack(alignment: .leading, spacing: 7) {
                    Button {
                        selectedCategory = .menu
                    } label: {
                        Label("应用程序菜单设置", systemImage: "arrow.right.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(.blue)
                    }
                    .buttonStyle(.plain)

                    Button {
                        selectedCategory = .colorAndDiag
                        diagnosticOutput = HeliosCommandRouter.helpText
                    } label: {
                        Label("CLI 与自动化指南", systemImage: "book")
                            .font(.system(size: 12))
                            .foregroundStyle(.blue)
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 6) {
                        Image(systemName: "globe").foregroundStyle(.blue)
                        Text("简体中文").foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12))
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }
        }
        .padding(10)
        .frame(width: 206)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
    }

    // MARK: Category 1 — 显示器 (With Active Upward Pointer Triangle on Selected Device Tab!)

    private var displaysCategoryPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                deviceStripTab(id: "OVERVIEW", title: "概览", icon: "list.bullet", isOverview: true, isOnline: true)

                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: 1, height: 48)
                    .padding(.bottom, 10)

                ForEach(topology.displays) { dev in
                    deviceStripTab(
                        id: dev.uuid,
                        title: dev.name,
                        icon: dev.kind == .builtIn ? "laptopcomputer" : (dev.kind == .virtualScreen ? "rectangle.dashed" : "display"),
                        isOverview: false,
                        isOnline: dev.isOnline
                    )
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 18)
            .background(Color.primary.opacity(0.035))
            .overlay(alignment: .bottom) {
                Divider()
            }

            ScrollView {
                if selectedDeviceTab == "OVERVIEW" {
                    displaysOverviewContent
                        .padding(24)
                } else if let dev = selectedDevice {
                    singleDisplayDetailContent(for: dev)
                        .padding(24)
                }
            }
        }
    }

    private func deviceStripTab(id: String, title: String, icon: String, isOverview: Bool, isOnline: Bool) -> some View {
        let isSelected = (selectedDeviceTab == id)
        return Button {
            selectedDeviceTab = id
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    if isOverview {
                        Circle()
                            .fill(isSelected ? Color.blue.opacity(0.18) : Color.primary.opacity(0.08))
                            .frame(width: 42, height: 42)
                            .overlay(
                                Image(systemName: icon)
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(isSelected ? Color.blue : Color.secondary)
                            )
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 34, weight: .regular))
                            .foregroundStyle(isSelected ? Color.blue : (isOnline ? Color.primary.opacity(0.75) : Color.secondary.opacity(0.65)))
                            .frame(width: 48, height: 42)

                        if !isOnline {
                            Image(systemName: "power.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.white, Color.secondary)
                                .offset(x: 2, y: 2)
                        }
                    }
                }

                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)

                // Upward pointer indicator matching Fig 3!
                TriangleUpShape()
                    .fill(isSelected ? Color(nsColor: .windowBackgroundColor) : Color.clear)
                    .frame(width: 14, height: 7)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var displaysOverviewContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsSectionCard(title: "全局连接管理") {
                SettingsToggleRow(
                    title: "接入外部显示器时自动断开内建屏幕 (自动开盖息屏)",
                    subtitle: "检测到活跃外接显示器时自动软断开内置屏；拔掉外接屏后 100% 自动恢复点亮内置屏。",
                    showHelp: coordinator.showInlineHelp,
                    isOn: $topology.autoDisconnectBuiltInOnExternal
                )
                Divider()
                HStack {
                    Button("恢复点亮所有屏幕") { topology.connectAllDisplays() }
                    Button("仅保留主屏幕 (其余软断开)") { try? topology.disconnectAllButMain() }
                    Button("互换同型号双屏左右位置") { try? layoutEngine.swapIdenticalDisplays(topology: topology) }
                }
                .padding(.top, 4)
            }

            SettingsSectionCard(title: "虚拟屏幕 (CGVirtualDisplay) 与远程/2K 镜像 HiDPI") {
                HStack(spacing: 10) {
                    Button("新建 16:9 4K HiDPI 虚拟屏") {
                        let v = VirtualScreenDefinition(name: "Helios 4K Virtual", aspectWidth: 16, aspectHeight: 9, hiDPI: true)
                        _ = try? virtualManager.createVirtualScreen(v, connectImmediately: true)
                        topology.refresh()
                    }
                    Button("新建 3:2 MateView 比例虚拟屏") {
                        let v = VirtualScreenDefinition(
                            name: "Helios 3:2 Virtual",
                            aspectWidth: 3,
                            aspectHeight: 2,
                            hiDPI: true,
                            useCustomResolutionList: true,
                            customResolutions: ["3840x2560", "1920x1280"]
                        )
                        _ = try? virtualManager.createVirtualScreen(v, connectImmediately: true)
                        topology.refresh()
                    }
                    if !virtualManager.definitions.isEmpty {
                        Button("销毁全部虚拟屏幕") { virtualManager.discardAll(topology: topology) }
                    }
                }
                ForEach(virtualManager.definitions) { vdef in
                    Divider()
                    HStack {
                        Text(vdef.name).font(.subheadline.weight(.medium))
                        Spacer()
                        Button(vdef.isConnected ? "断开" : "连接") {
                            try? virtualManager.setVirtualScreenConnected(id: vdef.id, connected: !vdef.isConnected, topology: topology)
                        }
                        Button("销毁") { virtualManager.discardVirtualScreen(id: vdef.id, topology: topology) }
                    }
                }
            }

            SettingsSectionCard(title: "实时画面串流、画中画与竖屏 iPad 随航") {
                HStack(spacing: 10) {
                    Button("启动主屏幕悬浮画中画") {
                        Task {
                            let cfg = StreamSessionConfig(specifierID: 1, title: "Helios 画中画", sourceKind: .display, sourceDisplayID: CGMainDisplayID())
                            try? await coordinator.streamManager.startStream(cfg)
                        }
                    }
                    Button("启动提词器水平翻转流") {
                        Task {
                            let cfg = StreamSessionConfig(specifierID: 2, title: "提词器镜像", sourceKind: .display, sourceDisplayID: CGMainDisplayID(), flipHorizontal: true)
                            try? await coordinator.streamManager.startStream(cfg)
                        }
                    }
                    Button("一键构建竖屏随航虚拟屏") {
                        Task {
                            _ = try? await coordinator.streamManager.setupPortraitSidecarWorkflow(virtualManager: virtualManager)
                            topology.refresh()
                        }
                    }
                    Button("关闭所有串流") { coordinator.streamManager.stopAllStreams() }
                }
            }
        }
    }

    private func singleDisplayDetailContent(for dev: DisplayDevice) -> some View {
        let typeText: String = {
            switch dev.kind {
            case .builtIn: return "Apple 内建显示屏"
            case .external: return "第三方外部显示器"
            case .virtualScreen: return "Helios 软件虚拟屏幕"
            case .sidecar: return "Apple iPad 随航显示屏"
            }
        }()

        return VStack(alignment: .leading, spacing: 20) {
            // Offline Reconnect Callout Banner when inspecting a soft-disconnected display
            if !dev.isOnline {
                HStack(spacing: 12) {
                    Image(systemName: "power.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("「\(dev.name)」当前处于软断开息屏状态")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("重新连接点亮后即可调整分辨率、刷新率与色彩配置。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("立即重新点亮") {
                        try? topology.setConnected(selector: dev.uuid, connected: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(14)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            }

            // Card 1: Basic Info + 视觉识别 + 更多信息...
            SettingsSectionCard(title: nil) {
                SettingsKeyValueRow(key: "显示器名称", value: dev.name)
                Divider()
                SettingsKeyValueRow(key: "显示器类型", value: typeText)
                Divider()
                HStack {
                    Text("显示器状态").font(.system(size: 13, weight: .medium))
                    Spacer()
                    Text(dev.isOnline ? (dev.isMain ? "已连接 (主显示屏)" : "已连接") : "已断开连接")
                        .font(.system(size: 13))
                        .foregroundStyle(dev.isOnline ? Color.secondary : Color.orange)
                    Toggle("", isOn: Binding(
                        get: { dev.isOnline },
                        set: { try? topology.setConnected(selector: dev.uuid, connected: $0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .disabled(dev.isOnline && !topology.canSafelyDisconnect(dev))
                }
                .padding(.vertical, 4)

                HStack(spacing: 10) {
                    Spacer()
                    Button("视觉识别") {
                        coordinator.flashVisualIdentification(for: dev)
                    }
                    .disabled(!dev.isOnline)

                    Button("更多信息...") {
                        diagnosticOutput = coordinator.diagnostics.generateEDIDReport(for: dev) + "\n\n" + coordinator.diagnostics.generateDPCDReport(for: dev)
                        showMoreInfoSheet = true
                    }
                }
                .padding(.top, 6)
            }
            .sheet(isPresented: $showMoreInfoSheet) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("\(dev.name) — 硬件 EDID 与 DPCD 底层信息").font(.headline)
                        Spacer()
                        Button("关闭") { showMoreInfoSheet = false }
                    }
                    ScrollView {
                        Text(diagnosticOutput)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(20)
                .frame(width: 680, height: 460)
            }

            // Card 2: 通用设置
            SettingsSectionCard(title: "通用设置") {
                SettingsToggleRow(
                    title: "显示在应用程序菜单中",
                    subtitle: "决定此显示器是否在右上角应用程序菜单中显示。",
                    showHelp: coordinator.showInlineHelp,
                    isOn: Binding(
                        get: { !coordinator.hiddenInMenuUUIDs.contains(dev.uuid) },
                        set: { show in
                            if show { coordinator.hiddenInMenuUUIDs.remove(dev.uuid) }
                            else { coordinator.hiddenInMenuUUIDs.insert(dev.uuid) }
                            coordinator.saveConfig()
                        }
                    )
                )
                Divider()
                SettingsToggleRow(
                    title: "键盘控制可调整此显示器",
                    subtitle: "确定此显示器是否受键盘亮度与音量快捷键调整影响。",
                    showHelp: coordinator.showInlineHelp,
                    isOn: Binding(
                        get: { !coordinator.keyboardDisabledUUIDs.contains(dev.uuid) },
                        set: { allow in
                            if allow { coordinator.keyboardDisabledUUIDs.remove(dev.uuid) }
                            else { coordinator.keyboardDisabledUUIDs.insert(dev.uuid) }
                            coordinator.saveConfig()
                        }
                    )
                )
                Divider()
                SettingsToggleRow(
                    title: "显示亮度尼特值",
                    subtitle: "在 App OSD 和菜单亮度滑块中显示用于亮度控制的物理尼特亮度值。",
                    showHelp: coordinator.showInlineHelp,
                    isOn: Binding(
                        get: { coordinator.showNitsInMenu },
                        set: { coordinator.showNitsInMenu = $0; coordinator.saveConfig() }
                    )
                )

                if showNitsRangeEditor {
                    let curRange = coordinator.customNitsRangeByUUID[dev.uuid] ?? [dev.minNominalNits, dev.maxNominalNits]
                    HStack(spacing: 12) {
                        Text("最小 Nits: \(Int(curRange[0]))")
                        Slider(value: Binding(
                            get: { curRange[0] },
                            set: { coordinator.customNitsRangeByUUID[dev.uuid] = [$0, curRange[1]]; coordinator.saveConfig() }
                        ), in: 1...100)
                        Text("峰值 Nits: \(Int(curRange[1]))")
                        Slider(value: Binding(
                            get: { curRange[1] },
                            set: { coordinator.customNitsRangeByUUID[dev.uuid] = [curRange[0], $0]; coordinator.saveConfig() }
                        ), in: 150...2000)
                    }
                    .font(.caption)
                    .padding(.top, 4)
                }

                HStack {
                    Spacer()
                    Button(showNitsRangeEditor ? "收起亮度尼特范围" : "配置亮度尼特范围...") {
                        showNitsRangeEditor.toggle()
                    }
                }
                .padding(.top, 4)
            }

            // Card 3: Direct Resolution, Refresh Rate & Orientation Controls (When Online)
            if dev.isOnline {
                SettingsSectionCard(title: "分辨率、刷新率与旋转方向") {
                    HStack {
                        Text("当前显示模式").font(.system(size: 13, weight: .medium))
                        Spacer()
                        Menu {
                            ForEach(dev.availableModes.prefix(35)) { m in
                                Button {
                                    try? coordinator.changeDisplayModeWithUndo(for: dev, to: m)
                                } label: {
                                    HStack {
                                        Text(m.formattedLabel)
                                        if m.modeNumber == dev.currentMode?.modeNumber { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } label: {
                            Text(dev.currentMode?.formattedLabel ?? "选择分辨率")
                                .font(.system(size: 12.5, design: .monospaced))
                        }
                        .frame(width: 280)
                    }
                    Divider()
                    HStack {
                        Text("屏幕旋转").font(.system(size: 13, weight: .medium))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { dev.rotation },
                            set: { try? topology.setRotation(for: dev, degrees: $0) }
                        )) {
                            Text("0° 标准").tag(0)
                            Text("90°").tag(90)
                            Text("180°").tag(180)
                            Text("270°").tag(270)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 260)
                    }
                }
            }

            HStack {
                Spacer()
                Button(showAdvancedDrawer ? "收起其他设置" : "其他设置...") {
                    withAnimation { showAdvancedDrawer.toggle() }
                }
            }

            if showAdvancedDrawer {
                SettingsSectionCard(title: "防篡改保护与底层硬件控制") {
                    let locked = layoutEngine.protectionRules[dev.uuid]?.hasAnyProtection ?? false
                    SettingsToggleRow(
                        title: "锁定当前分辨率、刷新率与 HDR 状态",
                        subtitle: "防止 macOS 睡眠唤醒或热插拔后刷新率掉回 60Hz 或主副屏错乱。",
                        showHelp: coordinator.showInlineHelp,
                        isOn: Binding(
                            get: { locked },
                            set: { layoutEngine.setProtectionAll(for: dev, enabled: $0); coordinator.saveConfig() }
                        )
                    )
                    Divider()
                    HStack(spacing: 10) {
                        Text("DDC 输入源一键切换:").font(.system(size: 13))
                        Spacer()
                        Button("USB-C") { _ = coordinator.ddc.switchInputSource(displayID: dev.displayID, inputValue: 0x1B) }
                        Button("DP 1") { _ = coordinator.ddc.switchInputSource(displayID: dev.displayID, inputValue: 0x0F) }
                        Button("HDMI 1") { _ = coordinator.ddc.switchInputSource(displayID: dev.displayID, inputValue: 0x11) }
                        Button("HDMI 2") { _ = coordinator.ddc.switchInputSource(displayID: dev.displayID, inputValue: 0x12) }
                    }
                    .padding(.vertical, 4)
                    Divider()
                    HStack(spacing: 10) {
                        Text("帧缓冲色彩重映射:").font(.system(size: 13))
                        Spacer()
                        Button("标准全彩") { coordinator.colorManager.setFramebufferRemap(for: dev, mode: .standard) }
                        Button("电子墨水灰度") { coordinator.colorManager.setFramebufferRemap(for: dev, mode: .grayscale) }
                        Button("硬件反色") { coordinator.colorManager.setFramebufferRemap(for: dev, mode: .inverted) }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: Category 2 — 显示组

    private var groupsCategoryPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("显示组与跨屏协同").font(.title2.bold())
                if let gIdx = groupEngine.groups.indices.first {
                    SettingsSectionCard(title: "默认显示组同步策略") {
                        SettingsToggleRow(
                            title: "按物理尼特 (Nits) 归一化同步多屏亮度",
                            subtitle: "将内建 XDR 屏与外接显示器的百分比映射为真实物理尼特亮度，保持跨屏肉眼明暗一致。",
                            showHelp: coordinator.showInlineHelp,
                            isOn: $groupEngine.groups[gIdx].synchronizeBrightnessInNits
                        )
                        Divider()
                        HStack {
                            Text("自动 PPI 逻辑字号匹配").font(.system(size: 13, weight: .medium))
                            Spacer()
                            Button("将所有屏幕加入编组并立即匹配 PPI 缩放") {
                                groupEngine.groups[gIdx].memberUUIDs = topology.displays.map(\.uuid)
                                groupEngine.applyUIScaleMatching(for: groupEngine.groups[gIdx], topology: topology)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .padding(24)
        }
    }

    // MARK: Category 3 — 应用程序 (With Custom KVM Preset & Event Hook Editors!)

    private var appAndKVMCategoryPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("应用程序与自动化").font(.title2.bold())

                SettingsSectionCard(title: "系统联动策略") {
                    SettingsToggleRow(
                        title: "外部显示器进入 HDR 模式时自动临时关闭夜览",
                        subtitle: "避免 macOS 夜览色温叠加导致 HDR 画面严重偏黄，退回 SDR 后自动恢复夜览。",
                        showHelp: coordinator.showInlineHelp,
                        isOn: $brightnessEngine.disableNightShiftInHDR
                    )
                }

                SettingsSectionCard(title: "一键工作区与软件 KVM 预设") {
                    ForEach(coordinator.kvmPresets) { preset in
                        HStack {
                            Image(systemName: preset.iconSymbol).foregroundStyle(.blue)
                            Text(preset.name).font(.system(size: 13, weight: .medium))
                            Spacer()
                            Button("立即应用") { coordinator.applyKVMScene(preset) }
                            Button {
                                coordinator.kvmPresets.removeAll { $0.id == preset.id }
                                coordinator.saveConfig()
                            } label: {
                                Image(systemName: "trash").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }
                    Divider()
                    HStack {
                        TextField("新预设名称，例如：切至台式机 DP 口", text: $newPresetName)
                            .textFieldStyle(.roundedBorder)
                        Button("保存当前状态为预设") {
                            guard !newPresetName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                            let builtInOff = !(topology.displays.first(where: { $0.kind == .builtIn })?.isOnline ?? true)
                            coordinator.kvmPresets.append(KVMScenePreset(name: newPresetName, disconnectBuiltInDisplay: builtInOff, targetBrightness: 0.8))
                            newPresetName = ""
                            coordinator.saveConfig()
                        }
                    }
                }

                SettingsSectionCard(title: "显示器连接 / 断开 / 睡眠 / 唤醒 Shell 脚本钩子") {
                    ForEach(coordinator.eventHooks) { hook in
                        HStack {
                            Text("[\(hook.event.rawValue)]").font(.caption.monospaced()).foregroundStyle(.blue)
                            Text(hook.shellCommand ?? hook.internalCommand ?? "").font(.caption.monospaced())
                            Spacer()
                            Button {
                                coordinator.eventHooks.removeAll { $0.id == hook.id }
                                coordinator.saveConfig()
                            } label: {
                                Image(systemName: "trash").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    HStack {
                        Picker("", selection: $newHookEvent) {
                            Text("连接时").tag(DisplayLifecycleEvent.onConnect)
                            Text("断开时").tag(DisplayLifecycleEvent.onDisconnect)
                            Text("睡眠时").tag(DisplayLifecycleEvent.onSleep)
                            Text("唤醒时").tag(DisplayLifecycleEvent.onWake)
                        }
                        .frame(width: 100)
                        TextField("输入要执行的 Shell 命令...", text: $newHookCommand)
                            .textFieldStyle(.roundedBorder)
                        Button("添加钩子") {
                            guard !newHookCommand.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                            coordinator.eventHooks.append(EventHookRule(event: newHookEvent, shellCommand: newHookCommand))
                            newHookCommand = ""
                            coordinator.saveConfig()
                        }
                    }
                }

                SettingsSectionCard(title: "CLI / HTTP / URL Scheme 开放接口") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("本地 HTTP 监听端口: http://127.0.0.1:\(coordinator.httpPort)/command/get?identifiers")
                        Text("自定义 URL Scheme: helios://set?nameLike=Color&connected=off")
                    }
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                }
            }
            .padding(24)
        }
    }

    // MARK: Category 4 — 菜单

    private var menuSettingsCategoryPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("菜单栏面板定制").font(.title2.bold())
                SettingsSectionCard(title: "菜单布局与外观") {
                    SettingsToggleRow(
                        title: "默认使用收起极简模式 (仅保留核心滑块与屏幕开关)",
                        subtitle: "点击菜单中的 ^ / v 胶囊按钮只会在面板内部平滑收起或展开列表，不会关闭菜单面板。",
                        showHelp: coordinator.showInlineHelp,
                        isOn: Binding(
                            get: { coordinator.menuCompactMode },
                            set: {
                                coordinator.collapsedDisplayUUIDs.removeAll()
                                coordinator.menuCompactMode = $0
                                coordinator.saveConfig()
                            }
                        )
                    )
                    Divider()
                    SettingsToggleRow(
                        title: "触控友好大间距菜单模式 (Touch Support)",
                        subtitle: "增大二级菜单行高与滑块触控热区，适配外接便携触控屏。",
                        showHelp: coordinator.showInlineHelp,
                        isOn: Binding(
                            get: { coordinator.touchFriendlyMenu },
                            set: { coordinator.touchFriendlyMenu = $0; coordinator.saveConfig() }
                        )
                    )
                    Divider()
                    SettingsToggleRow(
                        title: "在菜单滑块右侧显示实时尼特 (Nits) 读数",
                        subtitle: "关闭后仅显示百分比数值（如 100%）。",
                        showHelp: coordinator.showInlineHelp,
                        isOn: Binding(
                            get: { coordinator.showNitsInMenu },
                            set: { coordinator.showNitsInMenu = $0; coordinator.saveConfig() }
                        )
                    )
                }
            }
            .padding(24)
        }
    }

    // MARK: Category 5 — 键盘与 OSD

    private var keyboardAndOSDCategoryPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("键盘控制与屏幕指示器 (OSD)").font(.title2.bold())
                SettingsSectionCard(title: "OSD 样式与第三方刘海生态联动") {
                    HStack {
                        Text("OSD 呈现样式").font(.system(size: 13, weight: .medium))
                        Spacer()
                        Picker("", selection: $osdManager.style) {
                            Text("顶部灵动岛胶囊").tag(OSDPresentationStyle.dynamicIslandCapsule)
                            Text("底部毛玻璃浮窗").tag(OSDPresentationStyle.floatingLiquidGlass)
                            Text("macOS 原生 OSD").tag(OSDPresentationStyle.nativeMacOS)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 340)
                    }
                    Divider()
                    SettingsToggleRow(
                        title: "接管系统亮度与音量多媒体键",
                        subtitle: "需在「系统设置 → 隐私与安全性 → 辅助功能」中授权 Helios，使键盘亮度/音量键直接控制鼠标所在的外接显示器。",
                        showHelp: coordinator.showInlineHelp,
                        isOn: Binding(
                            get: { osdManager.interceptMediaKeys },
                            set: { osdManager.setMediaKeyInterception(enabled: $0) }
                        )
                    )
                    Divider()
                    SettingsToggleRow(
                        title: "向 MediaMate / Alcove / BoringNotch 广播 OSD 通知",
                        subtitle: "通过 DistributedNotificationCenter 发送标准化音量与亮度事件。",
                        showHelp: coordinator.showInlineHelp,
                        isOn: $osdManager.broadcastThirdPartyOSDNotifications
                    )
                }
            }
            .padding(24)
        }
    }

    // MARK: Category 6 — 色彩精修、3D LUT 与诊断控制台

    private var colorAndDiagnosticsCategoryPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("色彩精修、3D LUT 与链路诊断").font(.title2.bold())

                if let dev = selectedDevice {
                    SettingsSectionCard(title: "Color Profile Retouch & .cube 3D LUT — 目标: \(dev.name)") {
                        HStack { Text("饱和度").frame(width: 90, alignment: .leading); Slider(value: $retouchSaturation, in: 0.0...2.0); Text(String(format: "%.2f", retouchSaturation)).frame(width: 45) }
                        HStack { Text("对比度").frame(width: 90, alignment: .leading); Slider(value: $retouchContrast, in: 0.5...1.8); Text(String(format: "%.2f", retouchContrast)).frame(width: 45) }
                        HStack { Text("Gamma").frame(width: 90, alignment: .leading); Slider(value: $retouchGamma, in: 0.6...2.6); Text(String(format: "%.2f", retouchGamma)).frame(width: 45) }
                        HStack { Text("色温").frame(width: 90, alignment: .leading); Slider(value: $retouchKelvin, in: 3000...9500); Text("\(Int(retouchKelvin))K").frame(width: 45) }
                        HStack {
                            Text("全局锐化滤镜").frame(width: 90, alignment: .leading)
                            Slider(value: Binding(
                                get: { sharpenAmount },
                                set: { sharpenAmount = $0; coordinator.colorManager.setFilterValue(displayUUID: dev.uuid, filterName: "sharpenLuminance", value: $0, display: dev) }
                            ), in: 0.0...1.5)
                            Text(String(format: "%.2f", sharpenAmount)).frame(width: 45)
                        }
                        HStack(spacing: 10) {
                            Button("生成并应用 ICC 配置文件") {
                                let lut = CubeLUT.makeRetouchedLUT(saturation: Float(retouchSaturation), contrast: Float(retouchContrast), gamma: Float(retouchGamma), temperatureKelvin: Float(retouchKelvin))
                                let iccData = ICCProfileEngine.buildICCProfileData(description: "Helios Retouched - \(dev.name)", lut: lut)
                                let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("Helios-\(dev.uuid).icc")
                                try? iccData.write(to: outURL)
                                _ = coordinator.colorManager.iccEngine.applyProfile(url: outURL, to: dev.uuid)
                                lutStatusMessage = "ICC 生成并挂载成功 (\(iccData.count) 字节)"
                            }
                            Button("导入 .cube 3D LUT...") {
                                let panel = NSOpenPanel()
                                if let cubeType = UTType(filenameExtension: "cube") { panel.allowedContentTypes = [cubeType] }
                                if panel.runModal() == .OK, let url = panel.url,
                                   let txt = try? String(contentsOf: url, encoding: .utf8),
                                   let cube = try? CubeLUT.parse(cubeText: txt) {
                                    let iccData = ICCProfileEngine.buildICCProfileData(description: "Helios LUT - \(cube.title)", lut: cube)
                                    let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("Helios-LUT-\(dev.uuid).icc")
                                    try? iccData.write(to: outURL)
                                    _ = coordinator.colorManager.iccEngine.applyProfile(url: outURL, to: dev.uuid)
                                    lutStatusMessage = "已应用 3D LUT: \(cube.title)"
                                }
                            }
                            Button("恢复出厂色彩") {
                                coordinator.colorManager.iccEngine.resetProfileToFactory(displayUUID: dev.uuid)
                                coordinator.colorManager.resetColorAdjustments(for: dev)
                                sharpenAmount = 0
                                coordinator.colorManager.setFilterValue(displayUUID: dev.uuid, filterName: "sharpenLuminance", value: nil, display: dev)
                                lutStatusMessage = "已恢复出厂默认配置"
                            }
                        }
                        if !lutStatusMessage.isEmpty {
                            Text(lutStatusMessage).font(.caption).foregroundStyle(.green)
                        }
                    }

                    SettingsSectionCard(title: "底层链路诊断与内置 CLI 控制台") {
                        HStack(spacing: 8) {
                            Button("EDID 报告") { diagnosticOutput = coordinator.diagnostics.generateEDIDReport(for: dev) }
                            Button("DPCD 带宽报告") { diagnosticOutput = coordinator.diagnostics.generateDPCDReport(for: dev) }
                            Button("DSC 压缩报告") { diagnosticOutput = coordinator.diagnostics.generateDSCReport(for: dev) }
                            Button("CEC 探测") { diagnosticOutput = coordinator.cec.probeCECReport(displayID: dev.displayID) }
                        }
                        HStack {
                            TextField("输入 CLI 指令，例如: get -identifiers", text: $cliCommandInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))
                            Button("执行") {
                                let args = cliCommandInput.split(whereSeparator: \.isWhitespace).map(String.init)
                                diagnosticOutput = coordinator.commandRouter.execute(arguments: args).output
                            }
                        }
                        ScrollView {
                            Text(diagnosticOutput)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .padding(8)
                        }
                        .frame(height: 160)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(24)
        }
    }

    // MARK: Category 7 — 关于

    private var aboutCategoryPane: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "sun.max.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(.orange)
            Text("Helios Display Engine")
                .font(.title.bold())
            Text("版本 1.0.0 (Apple Silicon Native · 无试用期限制完全版)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("集成软断开息屏、自适应多屏锚点、Nits 编组同步、CGVirtualDisplay 虚拟屏、Apple Silicon DDC/CI、DP-AUX 原生 HDMI-CEC、免驱音频均衡器与 3D LUT ICC 色彩引擎。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Spacer()
        }
        .padding(32)
    }
}

// MARK: - Reusable Settings Card Components & Active Tab Pointer Shape

private struct TriangleUpShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

private struct SettingsSectionCard<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = title {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.primary)
                    .padding(.leading, 4)
            }
            VStack(alignment: .leading, spacing: 10) {
                content
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8))
        }
    }
}

private struct SettingsKeyValueRow: View {
    let key: String
    let value: String

    var body: some View {
        HStack {
            Text(key).font(.system(size: 13, weight: .medium))
            Spacer()
            Text(value).font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    let showHelp: Bool
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                if showHelp && !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.vertical, 2)
    }
}
