import SwiftUI
import AppKit
import UniformTypeIdentifiers
import HeliosKit

// MARK: - Intrinsic Height Preference Key & Smooth 120fps Accordion Fold Layout

private struct PopoverContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Custom animatable SwiftUI Layout that smoothly folds/unfolds its child height (`0.0 ... 1.0`) from bottom-to-top
/// without unmounting views or teleporting layout height on Frame 1!
private struct AccordionFoldLayout: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let sub = subviews.first else { return .zero }
        let natural = sub.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let clamped = max(0, min(1, progress))
        return CGSize(width: natural.width, height: natural.height * clamped)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let sub = subviews.first else { return }
        let natural = sub.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        // Anchor child's bottom to bounds.maxY so as bounds.height shrinks -> 0,
        // the drawer physically slides/folds UPWARD underneath the top sliders together with the rising '^' handle!
        sub.place(
            at: CGPoint(x: bounds.minX, y: bounds.maxY),
            anchor: .bottomLeading,
            proposal: ProposedViewSize(width: bounds.width, height: natural.height)
        )
    }
}

private struct CollapsibleFoldContainer<Content: View>: View {
    let isExpanded: Bool
    @ViewBuilder let content: Content

    var body: some View {
        AccordionFoldLayout(progress: isExpanded ? 1.0 : 0.0) {
            content
                .opacity(isExpanded ? 1.0 : 0.0)
                .scaleEffect(x: 1.0, y: isExpanded ? 1.0 : 0.94, anchor: .top)
        }
        .clipped()
        .allowsHitTesting(isExpanded)
        .accessibilityHidden(!isExpanded)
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
    var onOpenSystemSettings: (() -> Void)?
    var onPreferredHeightChange: ((CGFloat) -> Void)?
    var registerEscapeHandler: ((@escaping () -> Bool) -> Void)?
    var initialSubmenuKey: String?

    @State private var activeSubmenu: PopoverSubmenuRoute? = nil
    @State private var errorBanner: String? = nil
    @State private var pendingPowerOffUUID: String? = nil
    /// Tracks live preview index while user is actively dragging a display's resolution slider (commits ONLY on release!)
    @State private var draggingResNormalizedByUUID: [String: Double] = [:]

    public init(
        coordinator: HeliosCoordinator,
        onOpenDashboard: @escaping () -> Void,
        onOpenSystemSettings: (() -> Void)? = nil,
        onPreferredHeightChange: ((CGFloat) -> Void)? = nil,
        registerEscapeHandler: ((@escaping () -> Bool) -> Void)? = nil,
        initialSubmenuKey: String? = nil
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
        self.onOpenSystemSettings = onOpenSystemSettings
        self.onPreferredHeightChange = onPreferredHeightChange
        self.registerEscapeHandler = registerEscapeHandler
        self.initialSubmenuKey = initialSubmenuKey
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
        VStack(spacing: 0) {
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
                    .shadow(color: .black.opacity(0.22), radius: 14, x: 0, y: 6)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.8)
            )
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: PopoverContentHeightKey.self, value: geo.size.height)
                }
            )
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 20)

            // Absorbs any extra transparent NSPanel height at the BOTTOM so the glass card's TOP edge never budges even 1px!
            Spacer(minLength: 0)
        }
        .frame(width: 356)
        .onPreferenceChange(PopoverContentHeightKey.self) { h in
            onPreferredHeightChange?(h)
        }
        .onAppear {
            if let key = initialSubmenuKey, activeSubmenu == nil, let dev = onlineDisplays.first {
                switch key {
                case "kvm": activeSubmenu = .scenesAndKVM(dev)
                case "eq": activeSubmenu = .deviceAndEQ(dev)
                case "color": activeSubmenu = .colorModes(dev)
                case "input": activeSubmenu = .inputSources(dev)
                default: break
                }
            }
            registerEscapeHandler? {
                if activeSubmenu != nil {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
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
        let curModeLabel = dev.currentMode.map { "\($0.width)×\($0.height)" }
        let curRemap = colorManager.remapModeByUUID[dev.uuid] ?? .standard
        let remapLabel: String? = (curRemap == .standard) ? nil : (curRemap == .grayscale ? "墨水灰度" : "反色")

        VStack(spacing: 0) {
            // 1. Top Elevated Display Pill Header
            topDisplayHeaderCard(for: dev)

            // Undo Resolution Banner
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
                .padding(.top, 8)
            }

            // 2. Sliders (Volume smoothly folds its height via CollapsibleFoldContainer!)
            slidersSection(for: dev, isExpanded: !isCollapsed)
                .padding(.top, 10)

            // 3. Expanded Details: Smooth Accordion Fold-Up Container!
            CollapsibleFoldContainer(isExpanded: !isCollapsed) {
                VStack(spacing: 8) {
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
                }
                .padding(.top, 10)
            }

            // 4. Per-Display Expand / Collapse Capsule Pill Button (Smoothly rotates chevron & glides with drawer!)
            CollapseChevronPillButton(isCompact: isCollapsed) {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                    coordinator.toggleDisplayCollapsedInMenu(dev.uuid)
                }
                coordinator.saveConfig()
            }
            .padding(.top, 10)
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

            if dev.kind == .builtIn && topology.builtInAutoOpened {
                Text("自动点亮")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                    .help("因外接显示器断开而自动打开；重新接入外接显示器时将默认关闭内建屏")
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
                .help(
                    dev.kind != .builtIn && !(topology.displays.first(where: { $0.kind == .builtIn })?.isOnline ?? true)
                        ? "软断开此显示器并自动点亮内建显示屏"
                        : "软断开此显示屏"
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.95), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8))
    }

    // MARK: Smooth 120fps Sliders + Commit-on-Release Resolution Slider

    private func slidersSection(for dev: DisplayDevice, isExpanded: Bool) -> some View {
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

        return VStack(spacing: 0) {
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

            // 2. Volume (Smoothly folds up via CollapsibleFoldContainer when collapsing!)
            CollapsibleFoldContainer(isExpanded: isExpanded) {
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
                .padding(.top, 10)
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
                .padding(.top, 10)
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
                        submenuActionItem(
                            icon: "power.circle",
                            title: "开机自动启动",
                            checked: coordinator.launchAtLogin
                        ) {
                            coordinator.setLaunchAtLogin(!coordinator.launchAtLogin)
                        }
                        submenuActionItem(icon: "gearshape.2", title: "打开应用系统设置...") {
                            if let openSettings = onOpenSystemSettings {
                                openSettings()
                            } else {
                                onOpenDashboard()
                            }
                        }
                        submenuActionItem(icon: "sparkles.tv", title: "打开 Helios 设置主面板...") {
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
                                _ = coordinator.powerOffDisplaySafely(dev)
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
            Image(systemName: "chevron.up")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.primary.opacity(0.75))
                .rotationEffect(.degrees(isCompact ? 180 : 0))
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

// MARK: - 2. Helios Studio Window (Original Spatial Stage + Bento Inspector + 4-Pillar IA)

public enum StudioWorkspaceItem: String, CaseIterable, Identifiable {
    case displayStudio = "屏幕工作台"
    case virtualAndStreams = "虚拟屏与流媒体"
    case scenesAndAutomation = "场景与自动化"
    case hardwareLab = "硬件实验室"
    case systemSettings = "系统设置"

    public var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .displayStudio: return "sparkles.tv"
        case .virtualAndStreams: return "pip.enter"
        case .scenesAndAutomation: return "bolt.horizontal.circle"
        case .hardwareLab: return "waveform.path.ecg.rectangle"
        case .systemSettings: return "gearshape.2.fill"
        }
    }

    var subtitle: String {
        switch self {
        case .displayStudio: return "空间排布 · 缩放 · 色彩 · 硬件控制"
        case .virtualAndStreams: return "无头虚拟屏 · 画中画 · 竖屏随航"
        case .scenesAndAutomation: return "一键 KVM · 跨屏同步 · 脚本钩子"
        case .hardwareLab: return "EDID / DPCD / DSC 报文 · 终端"
        case .systemSettings: return "开机自启 · 菜单栏 · OSD · 开放网关"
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
    @ObservedObject var colorManager: ColorAndFilterManager
    @ObservedObject var logger = ConsoleLogger.shared

    @State private var activeWorkspace: StudioWorkspaceItem = .displayStudio
    @State private var selectedDisplayUUID: String = ""
    @State private var showAllModesSheet: Bool = false
    @State private var showNitsPopover: Bool = false

    @State private var newPresetName: String = ""
    @State private var newHookCommand: String = ""
    @State private var newHookEvent: DisplayLifecycleEvent = .onConnect

    @State private var selectedLabReportKind: Int = 0
    @State private var diagnosticOutput: String = ""
    @State private var cliCommandInput: String = "get -identifiers"
    @State private var lutStatusMessage: String = ""
    @State private var retouchSaturation: Double = 1.0
    @State private var retouchContrast: Double = 1.0
    @State private var retouchGamma: Double = 1.0
    @State private var retouchKelvin: Double = 6500
    @State private var sharpenAmount: Double = 0.0
    @State private var dragOffsetsByUUID: [String: CGSize] = [:]

    public init(coordinator: HeliosCoordinator, initialWorkspace: StudioWorkspaceItem = .displayStudio) {
        self.coordinator = coordinator
        self.topology = coordinator.topology
        self.layoutEngine = coordinator.layoutEngine
        self.groupEngine = coordinator.groupEngine
        self.virtualManager = coordinator.virtualManager
        self.osdManager = coordinator.osdManager
        self.audioManager = coordinator.audioManager
        self.brightnessEngine = coordinator.brightnessEngine
        self.colorManager = coordinator.colorManager
        self._activeWorkspace = State(initialValue: initialWorkspace)
    }

    private var activeDevice: DisplayDevice? {
        topology.resolveDisplay(uuid: selectedDisplayUUID)
            ?? topology.displays.first(where: \.isMain)
            ?? topology.displays.first(where: \.isOnline)
            ?? topology.displays.first
    }

    public var body: some View {
        HStack(spacing: 0) {
            studioSidebar

            Divider()

            ZStack {
                Color(nsColor: .windowBackgroundColor)
                    .ignoresSafeArea()

                switch activeWorkspace {
                case .displayStudio:
                    displayStudioPane
                case .virtualAndStreams:
                    virtualAndStreamsPane
                case .scenesAndAutomation:
                    scenesAndAutomationPane
                case .hardwareLab:
                    hardwareLabPane
                case .systemSettings:
                    systemSettingsPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if selectedDisplayUUID.isEmpty, let initial = activeDevice {
                selectedDisplayUUID = initial.uuid
            }
            coordinator.refreshLaunchAtLoginStatus()
            refreshLabReport()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            coordinator.refreshLaunchAtLoginStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("HeliosSelectStudioWorkspace"))) { note in
            if let raw = note.object as? String, let ws = StudioWorkspaceItem(rawValue: raw) {
                withAnimation(.easeInOut(duration: 0.15)) {
                    activeWorkspace = ws
                }
            }
        }
        .onChange(of: selectedDisplayUUID) { _, _ in
            refreshLabReport()
        }
    }

    // MARK: - Unified Studio Sidebar (Brand Header + Direct Device List + 4 Task Pillars)

    private var studioSidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Space for macOS window traffic lights
            Spacer().frame(height: 18)

            // Helios Brand Identity Card
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.orange, Color(red: 0.95, green: 0.35, blue: 0.15)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 34, height: 34)
                        .shadow(color: Color.orange.opacity(0.35), radius: 6, y: 2)

                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Helios Studio")
                        .font(.system(size: 14.5, weight: .bold, design: .rounded))
                    Text("\(topology.displays.filter(\.isOnline).count) 台点亮 · 共 \(topology.displays.count) 台设备")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)

            // Section 1: 4 Core Workspaces
            VStack(alignment: .leading, spacing: 4) {
                Text("工作空间")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 2)

                ForEach(StudioWorkspaceItem.allCases) { item in
                    let isSelected = (activeWorkspace == item)
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            activeWorkspace = item
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.symbolName)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(isSelected ? Color.orange : Color.secondary)
                                .frame(width: 22)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.rawValue)
                                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(.primary)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isSelected ? Color.orange.opacity(0.14) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(isSelected ? Color.orange.opacity(0.28) : Color.clear, lineWidth: 0.8)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Section 2: Direct Connected Hardware & Virtual Displays List (1-click jump from anywhere!)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("物理与虚拟屏幕")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button {
                        topology.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("刷新显示器拓扑")
                }
                .padding(.horizontal, 10)

                ForEach(topology.displays) { dev in
                    let isFocused = (activeDevice?.uuid == dev.uuid)
                    Button {
                        selectedDisplayUUID = dev.uuid
                        if activeWorkspace != .displayStudio && activeWorkspace != .hardwareLab {
                            activeWorkspace = .displayStudio
                        }
                    } label: {
                        HStack(spacing: 9) {
                            Circle()
                                .fill(dev.isOnline ? Color.green : Color.secondary.opacity(0.45))
                                .frame(width: 7, height: 7)

                            Image(systemName: dev.kind == .builtIn ? "laptopcomputer" : (dev.kind == .virtualScreen ? "rectangle.dashed" : "display"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(isFocused ? .primary : .secondary)
                                .frame(width: 16)

                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(dev.name)
                                        .font(.system(size: 12.5, weight: isFocused ? .semibold : .regular))
                                        .lineLimit(1)
                                    if dev.isMain {
                                        Text("主")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 0.5)
                                            .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                                    }
                                }
                                Text(verbatim: dev.isOnline ? (dev.currentMode.map { "\($0.width)×\($0.height) · \(Int($0.refreshRate))Hz" } ?? "在线") : "已息屏待命")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6.5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isFocused ? Color.primary.opacity(0.07) : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            // Quick Global Emergency Bar at Bottom of Sidebar
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    topology.connectAllDisplays()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sun.max.trianglebadge.exclamationmark")
                        Text("一键点亮全部屏幕")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)

                HStack {
                    Text(verbatim: "API :\(coordinator.httpPort)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Text("v1.0 Native")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 6)
            }
        }
        .padding(14)
        .frame(width: 224)
        .background(.ultraThinMaterial)
    }

    // MARK: - Pillar 1: 屏幕工作台 (Spatial Desk Stage + 2x2 Bento Inspector)

    private var displayStudioPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 1. Spatial Multi-Display Desk Stage
                spatialDeskStage

                // 2. Selected Display Bento Inspector
                if let dev = activeDevice {
                    selectedDisplayInspectorHeader(for: dev)

                    if !dev.isOnline {
                        offlineInspectorCallout(for: dev)
                    } else {
                        // Clean 2-Column Bento Grid: All display controls visible at a glance without hunting tabs!
                        HStack(alignment: .top, spacing: 16) {
                            VStack(spacing: 16) {
                                luminanceAndEyeCareBento(for: dev)
                                hardwareInputAndAudioBento(for: dev)
                            }
                            .frame(maxWidth: .infinity)

                            VStack(spacing: 16) {
                                scalingAndRefreshBento(for: dev)
                                colorAndFramebufferBento(for: dev)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .padding(22)
        }
    }

    // Visual Spatial Desk Stage (Proportional Monitors + Drag Arrangement + Quick Topology Bar)
    private var spatialDeskStage: some View {
        VStack(spacing: 0) {
            // Stage Toolbar
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.3x3.topleft.filled")
                        .foregroundStyle(.orange)
                    Text("空间桌面拓扑")
                        .font(.system(size: 13, weight: .bold))
                    Text("点击屏幕切换检视 · 双屏在线时可直接拖拽调整物理相对位置")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()

                HStack(spacing: 8) {
                    StagePillButton(icon: "display", title: "仅留主屏 (开盖息屏)") {
                        try? topology.disconnectAllButMain()
                    }
                    StagePillButton(icon: "rectangle.split.2x1", title: "全亮扩展") {
                        topology.connectAllDisplays()
                    }
                    if topology.displays.filter(\.isOnline).count >= 2 {
                        StagePillButton(icon: "arrow.left.arrow.right", title: "左右互换") {
                            try? layoutEngine.swapIdenticalDisplays(topology: topology)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(Color.primary.opacity(0.03))

            Divider()

            // Visual Canvas
            GeometryReader { geo in
                let online = topology.displays.filter(\.isOnline)
                let offline = topology.displays.filter { !$0.isOnline }

                ZStack {
                    // Subtle dot-grid studio backdrop
                    Canvas { ctx, size in
                        let step: CGFloat = 20
                        let dotColor = Color.primary.opacity(0.07)
                        var x: CGFloat = 14
                        while x < size.width {
                            var y: CGFloat = 14
                            while y < size.height {
                                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 2, height: 2)), with: .color(dotColor))
                                y += step
                            }
                            x += step
                        }
                    }

                    // Online Displays Positioned Proportionally around Center
                    let unionBounds: CGRect = online.reduce(.null) { acc, d in
                        let b = d.bounds.width > 0 ? d.bounds : CGRect(x: 0, y: 0, width: 1920, height: 1080)
                        return acc.union(b)
                    }
                    let safeUnion = unionBounds.isNull || unionBounds.width == 0
                        ? CGRect(x: 0, y: 0, width: 1920, height: 1200)
                        : unionBounds
                    let availW = max(200, geo.size.width - (offline.isEmpty ? 80 : 220))
                    let availH = max(120, geo.size.height - 36)
                    let scale = min(0.085, min(availW / max(1, safeUnion.width), availH / max(1, safeUnion.height)))
                    let centerAreaW = offline.isEmpty ? geo.size.width : (geo.size.width - 170)

                    ForEach(online) { dev in
                        let b = dev.bounds.width > 0 ? dev.bounds : CGRect(x: 0, y: 0, width: 1920, height: 1080)
                        let cardW = max(120, b.width * scale)
                        let cardH = max(78, b.height * scale)
                        let relX = (b.midX - safeUnion.midX) * scale
                        let relY = (b.midY - safeUnion.midY) * scale
                        let dragDelta = dragOffsetsByUUID[dev.uuid] ?? .zero
                        let isSelected = (activeDevice?.uuid == dev.uuid)

                        stageMonitorTile(for: dev, width: cardW, height: cardH, isSelected: isSelected)
                            .position(
                                x: centerAreaW * 0.5 + relX + dragDelta.width,
                                y: geo.size.height * 0.5 + relY + dragDelta.height
                            )
                            .gesture(
                                DragGesture()
                                    .onChanged { g in
                                        guard online.count >= 2 else { return }
                                        dragOffsetsByUUID[dev.uuid] = g.translation
                                    }
                                    .onEnded { g in
                                        dragOffsetsByUUID.removeValue(forKey: dev.uuid)
                                        guard online.count >= 2, hypot(g.translation.width, g.translation.height) > 8 else { return }
                                        let newOrigin = layoutEngine.snapPointToGrid(CGPoint(
                                            x: b.origin.x + g.translation.width / scale,
                                            y: b.origin.y + g.translation.height / scale
                                        ))
                                        try? topology.backend.setDisplayOrigin(displayID: dev.displayID, origin: newOrigin)
                                        topology.refresh()
                                    }
                            )
                    }

                    // Docked Tray on the Right for Soft-Disconnected Standby Screens (e.g. 内建显示屏)
                    if !offline.isEmpty {
                        VStack(alignment: .trailing, spacing: 8) {
                            Text("息屏待命槽")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)
                            ForEach(offline) { offDev in
                                let isSelected = (activeDevice?.uuid == offDev.uuid)
                                Button {
                                    selectedDisplayUUID = offDev.uuid
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            Image(systemName: offDev.kind == .builtIn ? "laptopcomputer.slash" : "display")
                                                .font(.system(size: 13))
                                                .foregroundStyle(.orange)
                                            Text(offDev.name)
                                                .font(.system(size: 12, weight: .semibold))
                                                .lineLimit(1)
                                        }
                                        HStack {
                                            Text("已断开")
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                            Spacer()
                                            Button("点亮") {
                                                try? topology.setConnected(selector: offDev.uuid, connected: true)
                                            }
                                            .font(.system(size: 10, weight: .bold))
                                            .buttonStyle(.borderedProminent)
                                            .tint(.orange)
                                            .controlSize(.mini)
                                        }
                                    }
                                    .padding(10)
                                    .frame(width: 146)
                                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.95), in: RoundedRectangle(cornerRadius: 11))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 11)
                                            .strokeBorder(isSelected ? Color.orange : Color.primary.opacity(0.12), lineWidth: isSelected ? 2 : 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .padding(.trailing, 16)
                    }
                }
            }
            .frame(height: 188)
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func stageMonitorTile(for dev: DisplayDevice, width: CGFloat, height: CGFloat, isSelected: Bool) -> some View {
        Button {
            selectedDisplayUUID = dev.uuid
        } label: {
            VStack(spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: dev.kind == .builtIn ? "laptopcomputer" : "display")
                        .font(.system(size: 11, weight: .semibold))
                    Text(dev.name)
                        .font(.system(size: 12, weight: .bold))
                        .lineLimit(1)
                    if dev.isMain {
                        Text("主屏")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.white.opacity(0.24), in: Capsule())
                    }
                }
                if let m = dev.currentMode {
                    Text(verbatim: "\(m.width) × \(m.height) · \(Int(m.refreshRate))Hz")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .opacity(0.9)
                }
                Text("\(Int(brightnessEngine.currentBrightnessInNits(for: dev).rounded())) nits")
                    .font(.system(size: 9.5, design: .monospaced))
                    .opacity(0.78)
            }
            .foregroundStyle(.white)
            .frame(width: width, height: height)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: isSelected
                                ? [Color(red: 0.16, green: 0.44, blue: 0.92), Color(red: 0.12, green: 0.28, blue: 0.68)]
                                : [Color(red: 0.24, green: 0.27, blue: 0.34), Color(red: 0.16, green: 0.18, blue: 0.23)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(isSelected ? Color.orange : Color.white.opacity(0.25), lineWidth: isSelected ? 2.2 : 1)
            )
            .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
        }
        .buttonStyle(.plain)
    }

    // Selected Display Action Header Bar
    private func selectedDisplayInspectorHeader(for dev: DisplayDevice) -> some View {
        HStack(spacing: 12) {
            Image(systemName: dev.kind == .builtIn ? "laptopcomputer" : "display")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(dev.name)
                        .font(.system(size: 18, weight: .bold))
                    Text("DisplayID #\(dev.displayID)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }

            Spacer()

            if dev.isOnline {
                Button {
                    coordinator.flashVisualIdentification(for: dev)
                } label: {
                    Label("闪烁定位", systemImage: "viewfinder")
                }
                .controlSize(.small)

                if !dev.isMain {
                    Button {
                        try? topology.setMain(for: dev)
                    } label: {
                        Label("设为主屏", systemImage: "star")
                    }
                    .controlSize(.small)
                }
            }

            if !dev.isOnline || topology.canSafelyDisconnect(dev) {
                Button {
                    try? topology.setConnected(selector: dev.uuid, connected: !dev.isOnline)
                } label: {
                    Label(dev.isOnline ? "软断开息屏" : "重新点亮屏幕", systemImage: dev.isOnline ? "moon.zzz.fill" : "bolt.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(dev.isOnline ? .secondary : .orange)
                .controlSize(.small)
            }
        }
    }

    private func offlineInspectorCallout(for dev: DisplayDevice) -> some View {
        HStack(spacing: 16) {
            Image(systemName: "laptopcomputer.slash")
                .font(.system(size: 32))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("「\(dev.name)」当前处于开盖息屏（软断开）状态")
                    .font(.headline)
                Text("此时 macOS WindowServer 已完全释放该屏幕合成缓冲，鼠标不会滑入黑屏区域，而自带键盘、触控板与 Touch ID 保持工作。断开外接显示器时会自动恢复点亮内建屏，重新接入外接显示器后也会自动恢复关闭；点击右上角「重新点亮屏幕」则切换为双屏常亮。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(20)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.orange.opacity(0.3), lineWidth: 1))
    }

    // Bento 1: Luminance, XDR, HDR & Eye Care
    private func luminanceAndEyeCareBento(for dev: DisplayDevice) -> some View {
        let curB = brightnessEngine.readBrightness(for: dev)
        let curNits = Int(brightnessEngine.currentBrightnessInNits(for: dev).rounded())
        let isXDR = brightnessEngine.xdrUpscalingEnabledByUUID[dev.uuid] ?? false

        return BentoCard(icon: "sun.max.fill", accent: .orange, title: "亮度、HDR 与护眼感知") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("组合亮度控制")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Text(verbatim: "\(Int((curB * 100).rounded()))% · 约 \(curNits) nits")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.orange)
                }

                Slider(
                    value: Binding(
                        get: { curB },
                        set: {
                            brightnessEngine.setBrightness(
                                for: dev,
                                value: $0,
                                ddc: coordinator.ddc,
                                colorManager: colorManager,
                                groupEngine: groupEngine,
                                topology: topology,
                                asyncHardware: true
                            )
                        }
                    ),
                    in: 0.0...1.0
                )
                .tint(.orange)

                // Quick Brightness Preset Chips + Custom Nits Range Popover
                HStack(spacing: 6) {
                    ForEach([("20%", 0.20), ("55%", 0.55), ("85%", 0.85), ("100%", 1.0)], id: \.0) { label, val in
                        Button(label) {
                            brightnessEngine.setBrightness(for: dev, value: val, ddc: coordinator.ddc, colorManager: colorManager, groupEngine: groupEngine, topology: topology, asyncHardware: true)
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                    }
                    Spacer()
                    Button("标定 Nits") { showNitsPopover.toggle() }
                        .font(.system(size: 11))
                        .controlSize(.small)
                        .popover(isPresented: $showNitsPopover) {
                            let curRange = coordinator.customNitsRangeByUUID[dev.uuid] ?? [dev.minNominalNits, dev.maxNominalNits]
                            VStack(alignment: .leading, spacing: 10) {
                                Text("物理尼特范围标定").font(.headline)
                                Text("最小亮度: \(Int(curRange[0])) nits")
                                Slider(value: Binding(get: { curRange[0] }, set: { coordinator.customNitsRangeByUUID[dev.uuid] = [$0, curRange[1]]; coordinator.saveConfig() }), in: 1...80)
                                Text("峰值亮度: \(Int(curRange[1])) nits")
                                Slider(value: Binding(get: { curRange[1] }, set: { coordinator.customNitsRangeByUUID[dev.uuid] = [curRange[0], $0]; coordinator.saveConfig() }), in: 200...2000)
                            }
                            .padding(14)
                            .frame(width: 240)
                        }
                }

                Divider()

                // Action Grid Tiles: HDR, XDR, Night Shift, True Tone
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    BentoToggleTile(
                        icon: "sun.max.trianglebadge.exclamationmark",
                        title: "XDR 激发提亮",
                        subtitle: isXDR ? "EDR 已激活" : "解锁峰值尼特",
                        isOn: isXDR
                    ) {
                        brightnessEngine.setXDRBrightnessUpscaling(for: dev, enabled: !isXDR)
                    }

                    BentoToggleTile(
                        icon: "square.3.layers.3d",
                        title: "HDR 高动态",
                        subtitle: dev.supportsHDR ? (dev.isHDREnabled ? "HDR10 开启" : "当前 SDR") : "硬件不支持",
                        isOn: dev.isHDREnabled
                    ) {
                        if dev.supportsHDR { try? topology.setHDR(for: dev, enabled: !dev.isHDREnabled) }
                    }

                    BentoToggleTile(
                        icon: "moon.stars.fill",
                        title: "系统夜览",
                        subtitle: brightnessEngine.nightShiftEnabled ? "暖色护眼中" : "已关闭",
                        isOn: brightnessEngine.nightShiftEnabled
                    ) {
                        brightnessEngine.setNightShift(enabled: !brightnessEngine.nightShiftEnabled)
                    }

                    BentoToggleTile(
                        icon: "circle.lefthalf.filled",
                        title: "深色外观",
                        subtitle: brightnessEngine.darkModeEnabled ? "Dark Mode" : "Light Mode",
                        isOn: brightnessEngine.darkModeEnabled
                    ) {
                        brightnessEngine.setDarkMode(enabled: !brightnessEngine.darkModeEnabled)
                    }
                }
            }
        }
    }

    // Bento 2: Visual Scaling Tiles, Refresh Rate, Rotation & Config Lock
    private func scalingAndRefreshBento(for dev: DisplayDevice) -> some View {
        let hidpiModes: [DisplayModeItem] = {
            var map: [Int: DisplayModeItem] = [:]
            for m in dev.availableModes where m.isHiDPI {
                if let old = map[m.width] {
                    if m.refreshRate > old.refreshRate { map[m.width] = m }
                } else {
                    map[m.width] = m
                }
            }
            return map.values.sorted { $0.width < $1.width }
        }()
        // Pick up to 5 representative scale tiers (like macOS Displays visual cards!)
        let tiers: [DisplayModeItem] = {
            guard hidpiModes.count > 5 else { return hidpiModes }
            let indices = [0, hidpiModes.count / 4, hidpiModes.count / 2, (hidpiModes.count * 3) / 4, hidpiModes.count - 1]
            var unique: [DisplayModeItem] = []
            for i in indices where !unique.contains(hidpiModes[i]) { unique.append(hidpiModes[i]) }
            return unique
        }()
        let isLocked = layoutEngine.protectionRules[dev.uuid]?.hasAnyProtection ?? false

        return BentoCard(icon: "viewfinder.rectangular", accent: .blue, title: "HiDPI 缩放档位、刷新率与防掉锁") {
            VStack(alignment: .leading, spacing: 12) {
                if !tiers.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(tiers) { m in
                            let selected = (m.width == dev.currentMode?.width && m.isHiDPI == dev.currentMode?.isHiDPI)
                            Button {
                                try? coordinator.changeDisplayModeWithUndo(for: dev, to: m)
                            } label: {
                                VStack(spacing: 3) {
                                    Text("Aa")
                                        .font(.system(size: max(11, min(18, 30000.0 / CGFloat(max(1000, m.width)))), weight: .bold, design: .rounded))
                                    Text(verbatim: "\(m.width)")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    Text(verbatim: "×\(m.height)")
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 9)
                                        .fill(selected ? Color.blue.opacity(0.16) : Color.primary.opacity(0.04))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9)
                                        .strokeBorder(selected ? Color.blue : Color.primary.opacity(0.08), lineWidth: selected ? 1.6 : 0.8)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack {
                    Button("全部 \(dev.availableModes.count) 种原始模式...") {
                        showAllModesSheet = true
                    }
                    .font(.system(size: 11.5))
                    .controlSize(.small)
                    .sheet(isPresented: $showAllModesSheet) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("\(dev.name) — 全部分辨率与刷新率模式").font(.headline)
                                Spacer()
                                Button("完成") { showAllModesSheet = false }
                            }
                            List(dev.availableModes) { m in
                                HStack {
                                    Text(m.formattedLabel).font(.system(.body, design: .monospaced))
                                    Spacer()
                                    if m.modeNumber == dev.currentMode?.modeNumber {
                                        Text("当前生效").foregroundStyle(.blue).font(.caption.bold())
                                    } else {
                                        Button("应用") {
                                            try? coordinator.changeDisplayModeWithUndo(for: dev, to: m)
                                        }
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                        .padding(18)
                        .frame(width: 520, height: 440)
                    }

                    Spacer()

                    if dev.kind == .builtIn {
                        Button("切换无刘海比例") {
                            let curNotch = dev.currentMode?.hasNotchArea ?? true
                            try? topology.selectMode(for: dev, notchEnabled: !curNotch)
                        }
                        .font(.system(size: 11.5))
                        .controlSize(.small)
                    }
                }

                Divider()

                HStack {
                    Text("屏幕旋转").font(.system(size: 12, weight: .medium))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { dev.rotation },
                        set: { try? topology.setRotation(for: dev, degrees: $0) }
                    )) {
                        Text("0°").tag(0)
                        Text("90°").tag(90)
                        Text("180°").tag(180)
                        Text("270°").tag(270)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                }

                BentoToggleTile(
                    icon: isLocked ? "lock.shield.fill" : "lock.open.display",
                    title: "防休眠唤醒掉高刷 / 防篡改锁定",
                    subtitle: isLocked ? "已锁定当前分辨率、刷新率与主屏身份" : "点击锁定当前显示配置防止系统重置",
                    isOn: isLocked
                ) {
                    layoutEngine.setProtectionAll(for: dev, enabled: !isLocked)
                    coordinator.saveConfig()
                }
            }
        }
    }

    // Bento 3: Hardware Input Source Switcher (DDC / CEC) & Driverless Audio 3-Band EQ
    private func hardwareInputAndAudioBento(for dev: DisplayDevice) -> some View {
        let audioSt = audioManager.state(for: dev.uuid)
        return BentoCard(icon: "cable.connector.horizontal", accent: .purple, title: "输入源切换 (KVM) 与免驱数字音频") {
            VStack(alignment: .leading, spacing: 12) {
                if dev.kind == .external {
                    Text("物理信号源一键盲切 (DDC VCP 0x60 / DP-AUX CEC)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        ForEach([("USB-C", UInt16(0x1B)), ("DP 1", UInt16(0x0F)), ("HDMI 1", UInt16(0x11)), ("HDMI 2", UInt16(0x12))], id: \.0) { label, code in
                            Button {
                                _ = coordinator.ddc.switchInputSource(displayID: dev.displayID, inputValue: code)
                            } label: {
                                Text(label)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    HStack(spacing: 8) {
                        Button("CEC 唤醒电视切至 Mac") {
                            _ = coordinator.cec.sendCEC(displayID: dev.displayID, action: .activeSource(physicalAddressHi: 0x10, physicalAddressLo: 0x00))
                        }
                        .controlSize(.small)
                        Button("CEC 电视待机") {
                            _ = coordinator.cec.sendCEC(displayID: dev.displayID, action: .standby)
                        }
                        .controlSize(.small)
                    }

                    Divider()
                }

                HStack {
                    Text(audioSt.useDriverlessSoftwareTap ? "免驱软件音频 Tap 音量" : "显示器音箱音量")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Text(audioSt.isMuted ? "静音" : "\(Int((audioSt.volume * 100).rounded()))%")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    Button {
                        audioManager.setMuted(for: dev, muted: !audioSt.isMuted, ddc: coordinator.ddc, cec: coordinator.cec)
                    } label: {
                        Image(systemName: audioSt.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    }
                    Slider(
                        value: Binding(
                            get: { audioSt.volume },
                            set: { audioManager.setVolume(for: dev, volume: $0, ddc: coordinator.ddc, cec: coordinator.cec, asyncHardware: true) }
                        ),
                        in: 0.0...1.0
                    )
                }

                // Compact 3-Band EQ Sliders
                VStack(spacing: 4) {
                    HStack {
                        Text("低频 100Hz").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 68, alignment: .leading)
                        Slider(value: Binding(get: { audioSt.bassGainDB }, set: { audioManager.setEqualizer(for: dev, bassDB: $0, midDB: audioSt.midGainDB, trebleDB: audioSt.trebleGainDB) }), in: -12...12)
                        Text(String(format: "%+.0fdB", audioSt.bassGainDB)).font(.system(size: 10.5, design: .monospaced)).frame(width: 38, alignment: .trailing)
                    }
                    HStack {
                        Text("中频 1kHz").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 68, alignment: .leading)
                        Slider(value: Binding(get: { audioSt.midGainDB }, set: { audioManager.setEqualizer(for: dev, bassDB: audioSt.bassGainDB, midDB: $0, trebleDB: audioSt.trebleGainDB) }), in: -12...12)
                        Text(String(format: "%+.0fdB", audioSt.midGainDB)).font(.system(size: 10.5, design: .monospaced)).frame(width: 38, alignment: .trailing)
                    }
                    HStack {
                        Text("高频 8kHz").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 68, alignment: .leading)
                        Slider(value: Binding(get: { audioSt.trebleGainDB }, set: { audioManager.setEqualizer(for: dev, bassDB: audioSt.bassGainDB, midDB: audioSt.midGainDB, trebleDB: $0) }), in: -12...12)
                        Text(String(format: "%+.0fdB", audioSt.trebleGainDB)).font(.system(size: 10.5, design: .monospaced)).frame(width: 38, alignment: .trailing)
                    }
                }
            }
        }
    }

    // Bento 4: Framebuffer E-Ink / Dithering + Zero-Overhead ICC Color Retouch & .cube 3D LUT
    private func colorAndFramebufferBento(for dev: DisplayDevice) -> some View {
        let curRemap = colorManager.remapModeByUUID[dev.uuid] ?? .standard
        let ditherOn = colorManager.isGPUDitheringEnabled(for: dev)

        return BentoCard(icon: "camera.filters", accent: .pink, title: "色彩引擎、3D LUT 与电子墨水屏") {
            VStack(alignment: .leading, spacing: 11) {
                // Hardware Framebuffer Mode Pills
                HStack(spacing: 6) {
                    ForEach([
                        ("全彩标准", FramebufferColorRemapMode.standard),
                        ("墨水阅读", FramebufferColorRemapMode.grayscale),
                        ("硬件反色", FramebufferColorRemapMode.inverted)
                    ], id: \.0) { title, mode in
                        let active = (curRemap == mode)
                        Button {
                            colorManager.setFramebufferRemap(for: dev, mode: mode)
                        } label: {
                            Text(title)
                                .font(.system(size: 11.5, weight: active ? .bold : .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(active ? Color.pink.opacity(0.16) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(active ? Color.pink : Color.clear, lineWidth: 1.2))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        colorManager.setGPUDithering(for: dev, enabled: !ditherOn)
                    } label: {
                        Text(ditherOn ? "禁抖动" : "开抖动")
                            .font(.system(size: 11.5, weight: !ditherOn ? .bold : .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(!ditherOn ? Color.pink.opacity(0.16) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .help("切换 Apple Silicon GPU 时域像素抖动 (Temporal Dithering)")
                }

                Divider()

                VStack(spacing: 5) {
                    HStack { Text("饱和度").font(.system(size: 11)).frame(width: 52, alignment: .leading); Slider(value: $retouchSaturation, in: 0.0...2.0); Text(String(format: "%.2f", retouchSaturation)).font(.system(size: 10.5, design: .monospaced)).frame(width: 36) }
                    HStack { Text("对比度").font(.system(size: 11)).frame(width: 52, alignment: .leading); Slider(value: $retouchContrast, in: 0.5...1.8); Text(String(format: "%.2f", retouchContrast)).font(.system(size: 10.5, design: .monospaced)).frame(width: 36) }
                    HStack { Text("色温").font(.system(size: 11)).frame(width: 52, alignment: .leading); Slider(value: $retouchKelvin, in: 3200...9300); Text("\(Int(retouchKelvin))K").font(.system(size: 10.5, design: .monospaced)).frame(width: 42) }
                    HStack {
                        Text("锐化").font(.system(size: 11)).frame(width: 52, alignment: .leading)
                        Slider(value: Binding(
                            get: { sharpenAmount },
                            set: { sharpenAmount = $0; colorManager.setFilterValue(displayUUID: dev.uuid, filterName: "sharpenLuminance", value: $0, display: dev) }
                        ), in: 0.0...1.5)
                        Text(String(format: "%.2f", sharpenAmount)).font(.system(size: 10.5, design: .monospaced)).frame(width: 36)
                    }
                }

                HStack(spacing: 8) {
                    Button("生成精修 ICC") {
                        let lut = CubeLUT.makeRetouchedLUT(saturation: Float(retouchSaturation), contrast: Float(retouchContrast), gamma: Float(retouchGamma), temperatureKelvin: Float(retouchKelvin))
                        let iccData = ICCProfileEngine.buildICCProfileData(description: "Helios Retouched - \(dev.name)", lut: lut)
                        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("Helios-\(dev.uuid).icc")
                        try? iccData.write(to: outURL)
                        _ = colorManager.iccEngine.applyProfile(url: outURL, to: dev.uuid)
                        lutStatusMessage = "已写入零损耗 ICC (\(iccData.count) B)"
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.pink)
                    .controlSize(.small)

                    Button("导入 .cube...") {
                        let panel = NSOpenPanel()
                        if let cubeType = UTType(filenameExtension: "cube") { panel.allowedContentTypes = [cubeType] }
                        if panel.runModal() == .OK, let url = panel.url,
                           let txt = try? String(contentsOf: url, encoding: .utf8),
                           let cube = try? CubeLUT.parse(cubeText: txt) {
                            let iccData = ICCProfileEngine.buildICCProfileData(description: "Helios LUT - \(cube.title)", lut: cube)
                            let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("Helios-LUT-\(dev.uuid).icc")
                            try? iccData.write(to: outURL)
                            _ = colorManager.iccEngine.applyProfile(url: outURL, to: dev.uuid)
                            lutStatusMessage = "已加载 \(cube.title)"
                        }
                    }
                    .controlSize(.small)

                    Spacer()

                    Button("还原") {
                        colorManager.iccEngine.resetProfileToFactory(displayUUID: dev.uuid)
                        colorManager.resetColorAdjustments(for: dev)
                        sharpenAmount = 0
                        colorManager.setFilterValue(displayUUID: dev.uuid, filterName: "sharpenLuminance", value: nil, display: dev)
                        lutStatusMessage = "已恢复默认色彩"
                    }
                    .controlSize(.small)
                }

                if !lutStatusMessage.isEmpty {
                    Text(lutStatusMessage).font(.system(size: 11)).foregroundStyle(.green)
                }
            }
        }
    }

    // MARK: - Pillar 2: 虚拟屏与流媒体 (Clean 2-Column Creative Hub)

    private var virtualAndStreamsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                WorkspaceHeader(title: "虚拟屏幕与实时画面流", subtitle: "无需物理诱骗器即可创建 HiDPI 虚拟显示器，或将任意画面以零拷贝画中画/提词器镜像输出。")

                HStack(alignment: .top, spacing: 16) {
                    BentoCard(icon: "rectangle.dashed.badge.record", accent: .blue, title: "CGVirtualDisplay 软件虚拟屏幕") {
                        VStack(alignment: .leading, spacing: 12) {
                            StudioFeatureActionCard(
                                icon: "display",
                                title: "创建 16:9 4K HiDPI 虚拟显示器",
                                desc: "适用于无头 Mac mini 远程桌面扩展或 2K 显示器超采样镜像。"
                            ) {
                                let v = VirtualScreenDefinition(name: "Helios 4K Virtual", aspectWidth: 16, aspectHeight: 9, hiDPI: true)
                                _ = try? virtualManager.createVirtualScreen(v, connectImmediately: true)
                                topology.refresh()
                            }

                            StudioFeatureActionCard(
                                icon: "aspectratio",
                                title: "创建 3:2 生产力比例虚拟显示器",
                                desc: "原生提供 3840×2560 / 1920×1280 黄金生产力长宽比。"
                            ) {
                                let v = VirtualScreenDefinition(name: "Helios 3:2 Virtual", aspectWidth: 3, aspectHeight: 2, hiDPI: true, useCustomResolutionList: true, customResolutions: ["3840x2560", "1920x1280"])
                                _ = try? virtualManager.createVirtualScreen(v, connectImmediately: true)
                                topology.refresh()
                            }

                            if !virtualManager.definitions.isEmpty {
                                Divider()
                                Text("已创建的虚拟屏幕 (\(virtualManager.definitions.count))").font(.caption.bold()).foregroundStyle(.secondary)
                                ForEach(virtualManager.definitions) { vdef in
                                    HStack {
                                        Text(vdef.name).font(.system(size: 13, weight: .semibold))
                                        Spacer()
                                        Button(vdef.isConnected ? "断开" : "连接") {
                                            try? virtualManager.setVirtualScreenConnected(id: vdef.id, connected: !vdef.isConnected, topology: topology)
                                        }
                                        .controlSize(.small)
                                        Button("销毁") {
                                            virtualManager.discardVirtualScreen(id: vdef.id, topology: topology)
                                        }
                                        .controlSize(.small)
                                    }
                                    .padding(8)
                                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)

                    BentoCard(icon: "pip.enter", accent: .purple, title: "画中画 (PiP)、提词器与竖屏随航") {
                        VStack(alignment: .leading, spacing: 12) {
                            StudioFeatureActionCard(
                                icon: "pip",
                                title: "启动主屏幕悬浮画中画小窗",
                                desc: "基于 ScreenCaptureKit 零拷贝采集，支持跨全屏空间置顶监看。"
                            ) {
                                Task {
                                    let cfg = StreamSessionConfig(specifierID: 1, title: "Helios 画中画", sourceKind: .display, sourceDisplayID: CGMainDisplayID())
                                    try? await coordinator.streamManager.startStream(cfg)
                                }
                            }

                            StudioFeatureActionCard(
                                icon: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                                title: "启动分光镜提词器水平翻转流",
                                desc: "将屏幕画面实时水平镜像翻转输出至提词器监视器。"
                            ) {
                                Task {
                                    let cfg = StreamSessionConfig(specifierID: 2, title: "Helios 提词器镜像", sourceKind: .display, sourceDisplayID: CGMainDisplayID(), flipHorizontal: true)
                                    try? await coordinator.streamManager.startStream(cfg)
                                }
                            }

                            StudioFeatureActionCard(
                                icon: "ipad.landscape",
                                title: "一键构建 iPad 竖屏随航工作流",
                                desc: "自动创建 3:4 竖屏虚拟桌面并旋转投射，突破苹果官方随航仅限横屏的限制。"
                            ) {
                                Task {
                                    _ = try? await coordinator.streamManager.setupPortraitSidecarWorkflow(virtualManager: virtualManager)
                                    topology.refresh()
                                }
                            }

                            if !coordinator.streamManager.sessions.isEmpty {
                                Button("关闭全部正在运行的画面流 (\(coordinator.streamManager.sessions.count))") {
                                    coordinator.streamManager.stopAllStreams()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.red)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(22)
        }
    }

    // MARK: - Pillar 3: 场景与自动化 (Visual Scene Cards + Multi-Display Sync + OSD/Keyboard + Hooks)

    private var scenesAndAutomationPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                WorkspaceHeader(title: "场景预设与智能联动", subtitle: "一键切换办公/阅读多屏拓扑，配置跨屏物理尼特对齐、灵动岛 OSD 以及插拔自动化脚本。")

                // Scene Bento Grid
                BentoCard(icon: "sparkles.rectangle.stack", accent: .orange, title: "一键工作区与软件 KVM 场景") {
                    VStack(alignment: .leading, spacing: 12) {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            ForEach(coordinator.kvmPresets) { preset in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Image(systemName: preset.iconSymbol)
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(.orange)
                                        Spacer()
                                        Button {
                                            coordinator.kvmPresets.removeAll { $0.id == preset.id }
                                            coordinator.saveConfig()
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.tertiary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    Text(preset.name)
                                        .font(.system(size: 13, weight: .bold))
                                        .lineLimit(1)
                                    Text(preset.disconnectBuiltInDisplay ? "软断开内建屏 · 亮度 \(Int((preset.targetBrightness ?? 0.8)*100))%" : "多屏全亮 · \(preset.enableHardwareGrayscaleEInk ? "墨水灰度" : "标准全彩")")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                    Button("立即切换") {
                                        coordinator.applyKVMScene(preset)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(.orange)
                                    .controlSize(.small)
                                }
                                .padding(12)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 11))
                            }
                        }

                        HStack {
                            TextField("输入新场景名称，将记录当前屏幕开关与亮度状态...", text: $newPresetName)
                                .textFieldStyle(.roundedBorder)
                            Button("保存当前状态为场景") {
                                guard !newPresetName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                                let builtInOff = !(topology.displays.first(where: { $0.kind == .builtIn })?.isOnline ?? true)
                                coordinator.kvmPresets.append(KVMScenePreset(name: newPresetName, disconnectBuiltInDisplay: builtInOff, targetBrightness: 0.8))
                                newPresetName = ""
                                coordinator.saveConfig()
                            }
                        }
                    }
                }

                HStack(alignment: .top, spacing: 16) {
                    BentoCard(icon: "rectangle.3.group", accent: .blue, title: "多屏感知与热插拔规则") {
                        VStack(alignment: .leading, spacing: 10) {
                            BentoToggleTile(
                                icon: "laptopcomputer.and.arrow.down",
                                title: "接入外接屏自动开盖息屏",
                                subtitle: "连上外接显示器自动软断开内建屏，拔线瞬间自动恢复内建屏",
                                isOn: topology.autoDisconnectBuiltInOnExternal
                            ) {
                                topology.autoDisconnectBuiltInOnExternal.toggle()
                                if topology.autoDisconnectBuiltInOnExternal {
                                    topology.refresh(forceReconcileBuiltIn: true)
                                }
                                coordinator.saveConfig()
                            }

                            if let gIdx = groupEngine.groups.indices.first {
                                BentoToggleTile(
                                    icon: "sun.max.circle",
                                    title: "跨屏物理尼特 (Nits) 亮度同步",
                                    subtitle: "按真实物理发光尼特曲线对齐内建 XDR 与外接屏亮度",
                                    isOn: groupEngine.groups[gIdx].synchronizeBrightnessInNits
                                ) {
                                    groupEngine.groups[gIdx].synchronizeBrightnessInNits.toggle()
                                    coordinator.saveConfig()
                                }
                            }

                            BentoToggleTile(
                                icon: "moon.zzz",
                                title: "进入 HDR 自动临时关闭夜览",
                                subtitle: "防止夜览暖色叠加导致外接 HDR 电影与游戏偏黄",
                                isOn: brightnessEngine.disableNightShiftInHDR
                            ) {
                                brightnessEngine.disableNightShiftInHDR.toggle()
                                coordinator.saveConfig()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)

                    BentoCard(icon: "keyboard", accent: .green, title: "快捷键、灵动岛 OSD 与菜单偏好") {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("OSD 样式", selection: $osdManager.style) {
                                Text("灵动岛胶囊").tag(OSDPresentationStyle.dynamicIslandCapsule)
                                Text("毛玻璃浮窗").tag(OSDPresentationStyle.floatingLiquidGlass)
                                Text("系统原生").tag(OSDPresentationStyle.nativeMacOS)
                            }
                            .pickerStyle(.segmented)

                            BentoToggleTile(
                                icon: "power.circle.fill",
                                title: "开机自动启动 (登录时自动运行)",
                                subtitle: coordinator.launchAtLoginStatusText,
                                isOn: coordinator.launchAtLogin
                            ) {
                                coordinator.setLaunchAtLogin(!coordinator.launchAtLogin)
                            }

                            BentoToggleTile(
                                icon: "menubar.dock.rectangle",
                                title: "菜单栏面板默认使用极简收起态",
                                subtitle: "打开菜单栏仅展示亮度与分辨率滑块，点 v 展开全部功能",
                                isOn: coordinator.menuCompactMode
                            ) {
                                coordinator.collapsedDisplayUUIDs.removeAll()
                                coordinator.menuCompactMode.toggle()
                                coordinator.saveConfig()
                            }

                            BentoToggleTile(
                                icon: "dot.radiowaves.left.and.right",
                                title: "联动第三方刘海软件 (MediaMate / Alcove)",
                                subtitle: "实时广播音量与亮度通知事件",
                                isOn: osdManager.broadcastThirdPartyOSDNotifications
                            ) {
                                osdManager.broadcastThirdPartyOSDNotifications.toggle()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                BentoCard(icon: "terminal", accent: .secondary, title: "显示器热插拔与睡眠唤醒 Shell 脚本钩子") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(coordinator.eventHooks) { hook in
                            HStack {
                                Text(hook.event.rawValue).font(.caption.bold().monospaced()).foregroundStyle(.orange)
                                Text(hook.shellCommand ?? "").font(.caption.monospaced())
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
                                Text("屏幕连接时").tag(DisplayLifecycleEvent.onConnect)
                                Text("屏幕断开时").tag(DisplayLifecycleEvent.onDisconnect)
                                Text("屏幕睡眠时").tag(DisplayLifecycleEvent.onSleep)
                                Text("屏幕唤醒时").tag(DisplayLifecycleEvent.onWake)
                            }
                            .frame(width: 120)
                            TextField("输入自定义 Shell 脚本，环境变量自动注入 HELIOS_DISPLAY_NAME...", text: $newHookCommand)
                                .textFieldStyle(.roundedBorder)
                            Button("添加触发器") {
                                guard !newHookCommand.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                                coordinator.eventHooks.append(EventHookRule(event: newHookEvent, shellCommand: newHookCommand))
                                newHookCommand = ""
                                coordinator.saveConfig()
                            }
                        }
                    }
                }
            }
            .padding(22)
        }
    }

    // MARK: - Pillar 4: 硬件实验室与终端 (Telemetry Strip + EDID/DPCD/DSC Inspector + Dark CLI Console)

    private var hardwareLabPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                WorkspaceHeader(title: "硬件实验室与内建终端", subtitle: "实时读取底层 I2C EDID、DisplayPort AUX DPCD 带宽寄存器、VESA DSC 压缩报文及执行 CLI 指令。")

                if let dev = activeDevice {
                    // 4 Hardware Telemetry Metric Cards
                    HStack(spacing: 12) {
                        TelemetryStatCard(
                            label: "物理尺寸与密度",
                            value: dev.diagonalInches > 0 ? String(format: "%.1f\" · %.0f PPI", dev.diagonalInches, dev.logicalPPI) : "软件虚拟缓冲",
                            sub: "Vendor \(dev.vendorNumber) · Model \(dev.modelNumber)"
                        )
                        TelemetryStatCard(
                            label: "当前渲染帧缓冲",
                            value: dev.currentMode.map { "\($0.pixelWidth)×\($0.pixelHeight)" } ?? "已断电离线",
                            sub: dev.currentMode.map { $0.isHiDPI ? "2x Retina HiDPI 超采样" : "1x 原生点对点" } ?? "Standby"
                        )
                        TelemetryStatCard(
                            label: "动态范围与色深",
                            value: dev.isHDREnabled ? "HDR10 PQ" : "SDR 标准动态",
                            sub: "峰值标称 \(Int(dev.maxNominalNits)) nits"
                        )
                        TelemetryStatCard(
                            label: "开放控制网关",
                            value: "HTTP :\(coordinator.httpPort)",
                            sub: "helios:// URL & CLI 就绪"
                        )
                    }

                    BentoCard(icon: "cpu", accent: .blue, title: "底层寄存器报文检视器 — \(dev.name)") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Picker("", selection: Binding(
                                    get: { selectedLabReportKind },
                                    set: { selectedLabReportKind = $0; refreshLabReport() }
                                )) {
                                    Text("EDID 硬件身份").tag(0)
                                    Text("DPCD 物理链路").tag(1)
                                    Text("DSC 显示流压缩").tag(2)
                                    Text("HDMI-CEC 隧道").tag(3)
                                    Text("快捷键接管状态").tag(4)
                                }
                                .pickerStyle(.segmented)

                                Spacer()

                                Button("复制报文") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(diagnosticOutput, forType: .string)
                                }
                                .controlSize(.small)

                                if dev.kind == .external {
                                    Button("VMM7100 转换芯片软复位") {
                                        _ = coordinator.diagnostics.resetVMM7100Adapter(for: dev)
                                    }
                                    .controlSize(.small)
                                }
                            }

                            ScrollView {
                                Text(diagnosticOutput)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(Color(red: 0.86, green: 0.92, blue: 0.98))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                                    .padding(12)
                            }
                            .frame(height: 230)
                            .background(Color(red: 0.09, green: 0.10, blue: 0.13), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }

                    BentoCard(icon: "apple.terminal", accent: .green, title: "交互式 CLI 命令台与实时日志流") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text("helios ❯")
                                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.orange)
                                TextField("输入命令，如: get -identifiers 或 set -nameLike=MateView -brightness=80%", text: $cliCommandInput)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12.5, design: .monospaced))
                                Button("运行") {
                                    let args = cliCommandInput.split(whereSeparator: \.isWhitespace).map(String.init)
                                    diagnosticOutput = coordinator.commandRouter.execute(arguments: args).output
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)
                            }

                            if !logger.entries.isEmpty {
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 3) {
                                        ForEach(logger.entries.suffix(25).reversed()) { entry in
                                            Text("[\(entry.level.rawValue)][\(entry.category)] \(entry.message)")
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .frame(height: 84)
                            }
                        }
                    }
                }
            }
            .padding(22)
        }
    }

    private func refreshLabReport() {
        guard let dev = activeDevice else { return }
        switch selectedLabReportKind {
        case 0: diagnosticOutput = coordinator.diagnostics.generateEDIDReport(for: dev)
        case 1: diagnosticOutput = coordinator.diagnostics.generateDPCDReport(for: dev)
        case 2: diagnosticOutput = coordinator.diagnostics.generateDSCReport(for: dev)
        case 3: diagnosticOutput = coordinator.cec.probeCECReport(displayID: dev.displayID)
        default: diagnosticOutput = coordinator.osdManager.generateKeyboardReport()
        }
    }

    // MARK: - Pillar 5: 应用系统设置 (Launch at Login, Menu Bar, OSD & Gateway Preferences)

    private var systemSettingsPane: some View {
        let installedInApps = coordinator.launchAtLoginManager.isInstalledInApplications
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                WorkspaceHeader(
                    title: "应用系统设置",
                    subtitle: "管理 Helios 开机自动启动、系统登录项状态、菜单栏交互与灵动岛 OSD 偏好及本地控制网关。"
                )

                HStack(alignment: .top, spacing: 16) {
                    BentoCard(icon: "power.circle.fill", accent: .orange, title: "开机自动启动与系统集成") {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                Image(systemName: coordinator.launchAtLogin ? "checkmark.seal.fill" : "power.circle")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(coordinator.launchAtLogin ? .white : .orange)
                                    .frame(width: 34, height: 34)
                                    .background(
                                        coordinator.launchAtLogin ? Color.orange : Color.orange.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("开机自动启动")
                                        .font(.system(size: 13.5, weight: .bold))
                                    Text(coordinator.launchAtLoginStatusText)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Spacer(minLength: 8)

                                Toggle("", isOn: Binding(
                                    get: { coordinator.launchAtLogin },
                                    set: { coordinator.setLaunchAtLogin($0) }
                                ))
                                .toggleStyle(.switch)
                                .tint(.orange)
                                .labelsHidden()
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(coordinator.launchAtLogin ? Color.orange.opacity(0.09) : Color.primary.opacity(0.035))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(coordinator.launchAtLogin ? Color.orange.opacity(0.35) : Color.primary.opacity(0.06), lineWidth: 0.9)
                            )

                            HStack(spacing: 8) {
                                Image(systemName: installedInApps ? "checkmark.circle.fill" : "info.circle.fill")
                                    .foregroundStyle(installedInApps ? .green : .orange)
                                    .font(.system(size: 12.5))
                                Text(installedInApps ? "已安装至应用程序目录 (/Applications/Helios.app)" : "当前运行路径: \(Bundle.main.bundlePath)")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Button("系统登录项设置...") {
                                    coordinator.openSystemLoginItemsSettings()
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 4)

                            Divider()

                            BentoToggleTile(
                                icon: "laptopcomputer.and.arrow.down",
                                title: "接入外接屏自动开盖息屏",
                                subtitle: "连上外接显示器自动软断开内建屏，拔线瞬间自动恢复",
                                isOn: topology.autoDisconnectBuiltInOnExternal
                            ) {
                                topology.autoDisconnectBuiltInOnExternal.toggle()
                                if topology.autoDisconnectBuiltInOnExternal {
                                    topology.refresh(forceReconcileBuiltIn: true)
                                }
                                coordinator.saveConfig()
                            }

                            BentoToggleTile(
                                icon: "moon.zzz",
                                title: "进入 HDR 自动临时关闭夜览",
                                subtitle: "防止夜览暖色叠加导致 HDR 影视与游戏画面偏色",
                                isOn: brightnessEngine.disableNightShiftInHDR
                            ) {
                                brightnessEngine.disableNightShiftInHDR.toggle()
                                coordinator.saveConfig()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)

                    BentoCard(icon: "menubar.rectangle", accent: .green, title: "菜单栏与灵动岛 OSD 外观") {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("OSD 样式", selection: Binding(
                                get: { osdManager.style },
                                set: { osdManager.style = $0; coordinator.saveConfig() }
                            )) {
                                Text("灵动岛胶囊").tag(OSDPresentationStyle.dynamicIslandCapsule)
                                Text("毛玻璃浮窗").tag(OSDPresentationStyle.floatingLiquidGlass)
                                Text("系统原生").tag(OSDPresentationStyle.nativeMacOS)
                            }
                            .pickerStyle(.segmented)

                            BentoToggleTile(
                                icon: "menubar.dock.rectangle",
                                title: "菜单栏面板默认极简收起",
                                subtitle: "打开菜单栏仅展示亮度与分辨率滑块，按需展开详情",
                                isOn: coordinator.menuCompactMode
                            ) {
                                coordinator.collapsedDisplayUUIDs.removeAll()
                                coordinator.menuCompactMode.toggle()
                                coordinator.saveConfig()
                            }

                            BentoToggleTile(
                                icon: "sun.max.circle",
                                title: "菜单栏显示物理尼特 (Nits) 读数",
                                subtitle: "在亮度百分比旁同步展示估算物理尼特亮度值",
                                isOn: coordinator.showNitsInMenu
                            ) {
                                coordinator.showNitsInMenu.toggle()
                                coordinator.saveConfig()
                            }

                            BentoToggleTile(
                                icon: "hand.tap",
                                title: "宽松菜单行距模式",
                                subtitle: "增大菜单栏子项点击热区，便于触控板与随航操作",
                                isOn: coordinator.touchFriendlyMenu
                            ) {
                                coordinator.touchFriendlyMenu.toggle()
                                coordinator.saveConfig()
                            }

                            BentoToggleTile(
                                icon: "dot.radiowaves.left.and.right",
                                title: "联动第三方刘海软件 (MediaMate / Alcove)",
                                subtitle: "调节亮度或音量时同步广播通知事件",
                                isOn: osdManager.broadcastThirdPartyOSDNotifications
                            ) {
                                osdManager.broadcastThirdPartyOSDNotifications.toggle()
                                coordinator.saveConfig()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                BentoCard(icon: "network", accent: .blue, title: "本地开放网关、CLI 与配置存储") {
                    HStack(spacing: 18) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("本地 HTTP 控制端口: 127.0.0.1:\(coordinator.httpPort)  ·  URL Scheme: helios://")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            Text("配置文件路径: \(coordinator.configFileLocation.path)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("在访达中显示配置文件") {
                            NSWorkspace.shared.activateFileViewerSelecting([coordinator.configFileLocation])
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(22)
        }
    }
}

// MARK: - Helios Studio Design System Primitives

private struct WorkspaceHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 21, weight: .bold, design: .rounded))
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        }
    }
}

private struct BentoCard<Content: View>: View {
    let icon: String
    let accent: Color
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(accent)
                    .frame(width: 24, height: 24)
                    .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Text(title)
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
            }

            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8))
    }
}

private struct BentoToggleTile: View {
    let icon: String
    let title: String
    let subtitle: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isOn ? .white : .secondary)
                    .frame(width: 28, height: 28)
                    .background(isOn ? Color.orange : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isOn ? Color.orange.opacity(0.09) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isOn ? Color.orange.opacity(0.35) : Color.primary.opacity(0.06), lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

private struct StagePillButton: View {
    let icon: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct StudioFeatureActionCard: View {
    let icon: String
    let title: String
    let desc: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.blue)
                .frame(width: 36, height: 36)
                .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(desc).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("启动", action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct TelemetryStatCard: View {
    let label: String
    let value: String
    let sub: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 14.5, weight: .bold, design: .monospaced))
                .lineLimit(1)
            Text(sub)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8))
    }
}
