import Foundation
import AppKit
import Network
import AppIntents
import ServiceManagement
import CHeliosBridge

// MARK: - Launch at Login Manager (SMAppService + LaunchAgent Fallback)

public enum LaunchAtLoginMethod: String, Codable, Equatable, Sendable {
    case smAppService = "SMAppService"
    case launchAgent = "LaunchAgent"
    case disabled = "Disabled"
}

public final class LaunchAtLoginManager {
    public static let bundleIdentifier = "com.helios.displayengine"
    public static let applicationsBundlePath = "/Applications/Helios.app"

    private let customLaunchAgentsDir: URL?
    private let allowSMAppService: Bool
    private let customExecutablePath: String?

    public init(
        customLaunchAgentsDir: URL? = nil,
        allowSMAppService: Bool = true,
        customExecutablePath: String? = nil
    ) {
        self.customLaunchAgentsDir = customLaunchAgentsDir
        self.allowSMAppService = allowSMAppService
        self.customExecutablePath = customExecutablePath
    }

    public var launchAgentPlistURL: URL {
        let dir = customLaunchAgentsDir
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        return dir.appendingPathComponent("\(Self.bundleIdentifier).plist")
    }

    public var isInstalledInApplications: Bool {
        FileManager.default.fileExists(atPath: Self.applicationsBundlePath)
    }

    public var resolvedExecutablePath: String {
        if let custom = customExecutablePath, !custom.isEmpty {
            return custom
        }
        let installedExec = "\(Self.applicationsBundlePath)/Contents/MacOS/Helios"
        if FileManager.default.isExecutableFile(atPath: installedExec) {
            return installedExec
        }
        let userAppsExec = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/Helios.app/Contents/MacOS/Helios").path
        if FileManager.default.isExecutableFile(atPath: userAppsExec) {
            return userAppsExec
        }
        return Bundle.main.executableURL?.path ?? installedExec
    }

    private var canUseSMAppServiceForCurrentBundle: Bool {
        guard allowSMAppService else { return false }
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        guard bundleURL.pathExtension.lowercased() == "app",
              Bundle.main.bundleIdentifier == Self.bundleIdentifier else {
            return false
        }
        // Only register via SMAppService when running from /Applications or ~/Applications
        // so temporary build folders (e.g. dist/Helios.app) never pollute macOS Login Items.
        return bundleURL.path == Self.applicationsBundlePath
            || bundleURL.path.hasPrefix("/Applications/")
            || bundleURL.path.contains("/Applications/")
    }

    public var activeMethod: LaunchAtLoginMethod {
        if allowSMAppService && SMAppService.mainApp.status == .enabled {
            return .smAppService
        }
        if isLaunchAgentEnabledOnDisk {
            return .launchAgent
        }
        return .disabled
    }

    public var isEnabled: Bool {
        activeMethod != .disabled
    }

    public var requiresSystemApproval: Bool {
        allowSMAppService && SMAppService.mainApp.status == .requiresApproval
    }

    private var isLaunchAgentEnabledOnDisk: Bool {
        guard let data = try? Data(contentsOf: launchAgentPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return false
        }
        return (plist["RunAtLoad"] as? Bool) ?? true
    }

    public var statusSummary: String {
        switch activeMethod {
        case .smAppService:
            return "已启用 · 已注册至 macOS 系统登录项 (/Applications/Helios.app)"
        case .launchAgent:
            return "已启用 · 登录 macOS 时自动在菜单栏后台静默启动"
        case .disabled:
            if requiresSystemApproval {
                return "待系统批准 · 请在「系统设置 → 通用 → 登录项」中允许 Helios"
            }
            return "未启用 · 重启或重新登录 macOS 后需手动打开 Helios"
        }
    }

    public static func buildLaunchAgentPlistData(
        executablePath: String,
        label: String = bundleIdentifier
    ) throws -> Data {
        let payload: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executablePath],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive"
        ]
        return try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginMethod {
        if enabled {
            if canUseSMAppServiceForCurrentBundle {
                do {
                    if SMAppService.mainApp.status != .enabled {
                        try SMAppService.mainApp.register()
                    }
                    if SMAppService.mainApp.status == .enabled {
                        // Clean up any fallback LaunchAgent plist so Helios never double-launches at login
                        if FileManager.default.fileExists(atPath: launchAgentPlistURL.path) {
                            try? FileManager.default.removeItem(at: launchAgentPlistURL)
                        }
                        return .smAppService
                    }
                } catch {
                    // Fall through to deterministic LaunchAgent plist registration (e.g. ad-hoc signature environments)
                }
            }

            if allowSMAppService && SMAppService.mainApp.status == .requiresApproval {
                try? SMAppService.mainApp.unregister()
            }

            let dir = launchAgentPlistURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let plistData = try Self.buildLaunchAgentPlistData(executablePath: resolvedExecutablePath)
            try plistData.write(to: launchAgentPlistURL, options: .atomic)
            return .launchAgent
        } else {
            if allowSMAppService {
                try? SMAppService.mainApp.unregister()
            }
            if FileManager.default.fileExists(atPath: launchAgentPlistURL.path) {
                try FileManager.default.removeItem(at: launchAgentPlistURL)
            }
            return .disabled
        }
    }
}

// MARK: - Persistent Settings Payload

public struct HeliosPersistedConfig: Codable {
    public var launchAtLogin: Bool? = nil
    public var httpPort: UInt16 = 55778
    public var httpEnabled: Bool = true
    public var apiToken: String? = nil
    public var touchFriendlyMenu: Bool = false
    public var menuCompactMode: Bool = false
    public var showInlineHelp: Bool = true
    public var showNitsInMenu: Bool = true
    public var hiddenInMenuUUIDs: Set<String> = []
    public var keyboardDisabledUUIDs: Set<String> = []
    public var customNitsRangeByUUID: [String: [Double]] = [:]
    public var autoDisconnectBuiltInOnExternal: Bool = false
    public var builtInClosedWithExternal: Bool = false
    public var builtInAutoOpened: Bool = false
    public var disableNightShiftInHDR: Bool = true
    public var osdStyle: OSDPresentationStyle = .dynamicIslandCapsule
    public var groups: [DisplayGroupConfig] = [DisplayGroupConfig()]
    public var protectionRules: [String: LayoutProtectionRule] = [:]
    public var virtualScreens: [VirtualScreenDefinition] = []
    public var networkDevices: [NetworkDeviceConfig] = []
    public var eventHooks: [EventHookRule] = []
    public var kvmPresets: [KVMScenePreset] = [
        KVMScenePreset(
            name: "外接独显模式 (开盖息屏)",
            iconSymbol: "display",
            disconnectBuiltInDisplay: true,
            targetBrightness: 0.80,
            enableHardwareGrayscaleEInk: false
        ),
        KVMScenePreset(
            name: "双屏协同扩展模式",
            iconSymbol: "rectangle.split.2x1",
            disconnectBuiltInDisplay: false,
            targetBrightness: 0.75,
            enableHardwareGrayscaleEInk: false
        ),
        KVMScenePreset(
            name: "电子墨水护眼阅读模式",
            iconSymbol: "book.pages",
            disconnectBuiltInDisplay: false,
            targetBrightness: 0.45,
            enableHardwareGrayscaleEInk: true
        )
    ]

    public init() {}

    public init(from decoder: Decoder) throws {
        let defaults = HeliosPersistedConfig()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin)
        self.httpPort = try c.decodeIfPresent(UInt16.self, forKey: .httpPort) ?? defaults.httpPort
        self.httpEnabled = try c.decodeIfPresent(Bool.self, forKey: .httpEnabled) ?? defaults.httpEnabled
        self.apiToken = try c.decodeIfPresent(String.self, forKey: .apiToken)
        self.touchFriendlyMenu = try c.decodeIfPresent(Bool.self, forKey: .touchFriendlyMenu) ?? defaults.touchFriendlyMenu
        self.menuCompactMode = try c.decodeIfPresent(Bool.self, forKey: .menuCompactMode) ?? defaults.menuCompactMode
        self.showInlineHelp = try c.decodeIfPresent(Bool.self, forKey: .showInlineHelp) ?? defaults.showInlineHelp
        self.showNitsInMenu = try c.decodeIfPresent(Bool.self, forKey: .showNitsInMenu) ?? defaults.showNitsInMenu
        self.hiddenInMenuUUIDs = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenInMenuUUIDs) ?? defaults.hiddenInMenuUUIDs
        self.keyboardDisabledUUIDs = try c.decodeIfPresent(Set<String>.self, forKey: .keyboardDisabledUUIDs) ?? defaults.keyboardDisabledUUIDs
        self.customNitsRangeByUUID = try c.decodeIfPresent([String: [Double]].self, forKey: .customNitsRangeByUUID) ?? defaults.customNitsRangeByUUID
        self.autoDisconnectBuiltInOnExternal = try c.decodeIfPresent(Bool.self, forKey: .autoDisconnectBuiltInOnExternal) ?? defaults.autoDisconnectBuiltInOnExternal
        self.builtInClosedWithExternal = try c.decodeIfPresent(Bool.self, forKey: .builtInClosedWithExternal) ?? defaults.builtInClosedWithExternal
        self.builtInAutoOpened = try c.decodeIfPresent(Bool.self, forKey: .builtInAutoOpened) ?? defaults.builtInAutoOpened
        self.disableNightShiftInHDR = try c.decodeIfPresent(Bool.self, forKey: .disableNightShiftInHDR) ?? defaults.disableNightShiftInHDR
        self.osdStyle = try c.decodeIfPresent(OSDPresentationStyle.self, forKey: .osdStyle) ?? defaults.osdStyle
        self.groups = try c.decodeIfPresent([DisplayGroupConfig].self, forKey: .groups) ?? defaults.groups
        self.protectionRules = try c.decodeIfPresent([String: LayoutProtectionRule].self, forKey: .protectionRules) ?? defaults.protectionRules
        self.virtualScreens = try c.decodeIfPresent([VirtualScreenDefinition].self, forKey: .virtualScreens) ?? defaults.virtualScreens
        self.networkDevices = try c.decodeIfPresent([NetworkDeviceConfig].self, forKey: .networkDevices) ?? defaults.networkDevices
        self.eventHooks = try c.decodeIfPresent([EventHookRule].self, forKey: .eventHooks) ?? defaults.eventHooks
        self.kvmPresets = try c.decodeIfPresent([KVMScenePreset].self, forKey: .kvmPresets) ?? defaults.kvmPresets
    }
}

// MARK: - Central Helios Coordinator

public final class HeliosCoordinator: ObservableObject {
    public static let shared = HeliosCoordinator()

    public let topology: DisplayTopologyManager
    public let layoutEngine = AdaptiveLayoutEngine()
    public let groupEngine = DisplayGroupEngine()
    public let virtualManager = VirtualScreenManager()
    public let streamManager = StreamingAndSidecarManager()
    public let ddc = DDCCIController()
    public let cec = DPCDCECController()
    public let networkController = NetworkDeviceController()
    public let audioManager = SoftwareAudioManager()
    public let colorManager = ColorAndFilterManager()
    public let brightnessEngine = BrightnessAndAppleEngine()
    public let diagnostics = DisplayDiagnosticsEngine()
    public let osdManager = OSDAndMediaKeysManager()
    public let launchAtLoginManager: LaunchAtLoginManager

    @Published public var launchAtLogin: Bool = false
    @Published public var launchAtLoginStatusText: String = "未启用 · 重启或重新登录 macOS 后需手动打开 Helios"
    @Published public var eventHooks: [EventHookRule] = []
    @Published public var kvmPresets: [KVMScenePreset] = []
    @Published public var touchFriendlyMenu: Bool = false
    @Published public var menuCompactMode: Bool = false
    @Published public var collapsedDisplayUUIDs: Set<String> = []
    @Published public var lastUndoableModeByUUID: [String: (modeNumber: Int32, label: String)] = [:]
    @Published public var showInlineHelp: Bool = true
    @Published public var showNitsInMenu: Bool = true
    @Published public var hiddenInMenuUUIDs: Set<String> = []
    @Published public var keyboardDisabledUUIDs: Set<String> = []
    @Published public var customNitsRangeByUUID: [String: [Double]] = [:]
    @Published public var httpPort: UInt16 = 55778
    @Published public var apiToken: String? = nil

    public private(set) lazy var commandRouter = HeliosCommandRouter(coordinator: self)
    public private(set) var httpServer: HeliosHTTPServer?

    private let configFileURL: URL
    public var configFileLocation: URL { configFileURL }
    private var reconfigRegistered = false
    private var pendingReconfigRefreshWork: DispatchWorkItem?

    public init(
        topologyBackend: DisplayTopologyBackend = LiveMacDisplayBackend(),
        configURL: URL? = nil,
        launchAtLoginManager: LaunchAtLoginManager = LaunchAtLoginManager()
    ) {
        self.topology = DisplayTopologyManager(backend: topologyBackend, deferInitialRefresh: true)
        self.launchAtLoginManager = launchAtLoginManager
        if let customURL = configURL {
            self.configFileURL = customURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let dir = appSupport.appendingPathComponent("Helios", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.configFileURL = dir.appendingPathComponent("config.json")
        }

        loadConfig()
        refreshLaunchAtLoginStatus()
        bindCallbacks()
        topology.refresh(forceReconcileBuiltIn: true)
    }

    public func refreshLaunchAtLoginStatus() {
        let enabled = launchAtLoginManager.isEnabled
        let summary = launchAtLoginManager.statusSummary
        if Thread.isMainThread {
            self.launchAtLogin = enabled
            self.launchAtLoginStatusText = summary
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.launchAtLogin = enabled
                self?.launchAtLoginStatusText = summary
            }
        }
    }

    @discardableResult
    public func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        do {
            let method = try launchAtLoginManager.setEnabled(enabled)
            refreshLaunchAtLoginStatus()
            saveConfig()
            ConsoleLogger.shared.log(
                .info,
                category: "LaunchAtLogin",
                enabled ? "已开启开机自动启动 (\(method.rawValue))" : "已关闭开机自动启动"
            )
            return launchAtLoginManager.isEnabled == enabled
        } catch {
            refreshLaunchAtLoginStatus()
            ConsoleLogger.shared.log(.error, category: "LaunchAtLogin", "设置开机自动启动失败: \(error.localizedDescription)")
            return false
        }
    }

    public func openSystemLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func bindCallbacks() {
        topology.onTopologyChanged = { [weak self] oldList, newList in
            guard let self = self else { return }
            self.handleTopologyDiff(old: oldList, new: newList)
        }

        topology.onBuiltInAutoRecovered = { [weak self] builtIn in
            guard let self = self else { return }
            _ = ODWakeLocalDisplayActivity()
            self.brightnessEngine.ensureMinimumVisibleBrightness(for: builtIn, colorManager: self.colorManager)
        }

        topology.onBuiltInMemoryStateChanged = { [weak self] in
            self?.saveConfig()
        }

        osdManager.onMediaKeyAction = { [weak self] keyCode in
            self?.handleInterceptedMediaKey(keyCode)
        }

        // Distributed Notification IPC listener
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.helios.cli.command"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let cmdLine = note.userInfo?["args"] as? [String] else { return }
            _ = self?.commandRouter.execute(arguments: cmdLine)
        }
    }

    public func scheduleCoalescedTopologyRefresh(delay: TimeInterval = 0.12) {
        let scheduleBlock = { [weak self] in
            guard let self = self else { return }
            self.pendingReconfigRefreshWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.pendingReconfigRefreshWork = nil
                self.topology.refresh()
            }
            self.pendingReconfigRefreshWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
        if Thread.isMainThread {
            scheduleBlock()
        } else {
            DispatchQueue.main.async(execute: scheduleBlock)
        }
    }

    @discardableResult
    public func powerOffDisplaySafely(_ dev: DisplayDevice) -> Bool {
        if dev.kind != .builtIn {
            let hasOtherOnlinePhysical = topology.displays.contains {
                $0.uuid != dev.uuid && $0.isPhysicalDisplay && $0.isOnline
            }
            if !hasOtherOnlinePhysical,
               let offlineBuiltIn = topology.displays.first(where: { $0.kind == .builtIn && !$0.isOnline }) {
                ConsoleLogger.shared.log(
                    .info,
                    category: "BlackoutGuard",
                    "发送外接显示器待机指令前自动点亮内建显示屏「\(offlineBuiltIn.name)」，防止黑屏"
                )
                topology.autoOpenBuiltInForExternalFallback()
            }
        }
        return ddc.powerOffDisplay(displayID: dev.displayID)
    }

    public func registerSystemObserversAndServer() {
        if !reconfigRegistered {
            reconfigRegistered = true
            let selfPtr = Unmanaged.passUnretained(self).toOpaque()
            CGDisplayRegisterReconfigurationCallback({ _, flags, userInfo in
                guard let userInfo = userInfo else { return }
                // Wait until configuration transaction finishes
                if flags.contains(.beginConfigurationFlag) { return }
                let coord = Unmanaged<HeliosCoordinator>.fromOpaque(userInfo).takeUnretainedValue()
                coord.scheduleCoalescedTopologyRefresh(delay: 0.12)
            }, selfPtr)

            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.scheduleCoalescedTopologyRefresh(delay: 0.15)
            }

            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.fireLifecycleHooks(event: .onSleep, display: nil)
            }

            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self = self else { return }
                self.topology.refresh(forceReconcileBuiltIn: true)
                if self.layoutEngine.autoApplyProtection {
                    self.layoutEngine.enforceProtections(topology: self.topology)
                }
                self.fireLifecycleHooks(event: .onWake, display: nil)
            }
        }

        startHTTPServer(port: httpPort)
    }

    public func startHTTPServer(port: UInt16) {
        httpServer?.stop()
        let srv = HeliosHTTPServer(port: port) { [weak self] queryArgs in
            guard let self = self else { return (500, "Coordinator unavailable") }
            let result = self.commandRouter.execute(arguments: queryArgs)
            return (result.exitCode == 0 ? 200 : 400, result.output)
        }
        srv.start()
        self.httpServer = srv
    }

    private func handleTopologyDiff(old: [DisplayDevice], new: [DisplayDevice]) {
        let oldOnline = Set(old.filter(\.isOnline).map(\.uuid))
        let newOnline = Set(new.filter(\.isOnline).map(\.uuid))

        for addedUUID in newOnline.subtracting(oldOnline) {
            if let dev = new.first(where: { $0.uuid == addedUUID }) {
                fireLifecycleHooks(event: .onConnect, display: dev)
            }
        }
        for removedUUID in oldOnline.subtracting(newOnline) {
            if let dev = old.first(where: { $0.uuid == removedUUID }) {
                fireLifecycleHooks(event: .onDisconnect, display: dev)
            }
        }

        virtualManager.syncAssociations(topology: topology)
        if layoutEngine.autoApplyProtection {
            layoutEngine.enforceProtections(topology: topology)
        }
        let anyHDR = new.contains { $0.isOnline && $0.isHDREnabled }
        brightnessEngine.handleHDRTransition(anyDisplayInHDR: anyHDR)
    }

    // MARK: Lifecycle Event Hooks & One-Click Software KVM Scene Execution

    public func fireLifecycleHooks(event: DisplayLifecycleEvent, display: DisplayDevice?) {
        for hook in eventHooks where hook.enabled && hook.event == event {
            if let targetUUID = hook.displayUUID, !targetUUID.isEmpty, targetUUID != display?.uuid {
                continue
            }
            if let internalCmd = hook.internalCommand, !internalCmd.isEmpty {
                let tokens = internalCmd.split(whereSeparator: \.isWhitespace).map(String.init)
                _ = commandRouter.execute(arguments: tokens)
            }
            if let shell = hook.shellCommand, !shell.isEmpty {
                runShellAsync(shell, envDisplay: display)
            }
        }
    }

    private func runShellAsync(_ script: String, envDisplay: DisplayDevice?) {
        DispatchQueue.global(qos: .utility).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-c", script]
            var env = ProcessInfo.processInfo.environment
            if let d = envDisplay {
                env["HELIOS_DISPLAY_NAME"] = d.name
                env["HELIOS_DISPLAY_UUID"] = d.uuid
                env["HELIOS_DISPLAY_ID"] = String(d.displayID)
            }
            proc.environment = env
            try? proc.run()
        }
    }

    public func applyKVMScene(_ preset: KVMScenePreset) {
        ConsoleLogger.shared.log(.info, category: "KVM", "正在切换工作区场景: \(preset.name)")

        if preset.disconnectBuiltInDisplay {
            if let builtIn = topology.displays.first(where: { $0.kind == .builtIn && $0.isOnline }) {
                try? topology.setConnected(selector: builtIn.uuid, connected: false)
            }
        } else {
            topology.connectAllDisplays()
        }

        let targetDev = preset.targetDisplayNameLike.flatMap { topology.resolveDisplay(nameLike: $0) }
            ?? topology.displays.first(where: { $0.isOnline && $0.kind == .external })
            ?? topology.displays.first(where: \.isOnline)

        if let dev = targetDev {
            if let vcpInput = preset.ddcInputSourceVCPValue {
                _ = ddc.switchInputSource(displayID: dev.displayID, inputValue: vcpInput)
            }
            if let b = preset.targetBrightness {
                brightnessEngine.setBrightness(
                    for: dev,
                    value: b,
                    ddc: ddc,
                    colorManager: colorManager,
                    groupEngine: groupEngine,
                    topology: topology
                )
            }
            _ = colorManager.setFramebufferRemap(
                for: dev,
                mode: preset.enableHardwareGrayscaleEInk ? .grayscale : .standard
            )
            Task { @MainActor in
                osdManager.presentOSD(
                    kind: .custom,
                    value: preset.targetBrightness ?? 1.0,
                    displayID: dev.displayID,
                    deviceName: dev.name,
                    customText: preset.name,
                    iconSymbol: preset.iconSymbol
                )
            }
        }

        if let script = preset.shellScriptAfterSwitch, !script.isEmpty {
            runShellAsync(script, envDisplay: targetDev)
        }
    }

    public func isDisplayCollapsedInMenu(_ uuid: String) -> Bool {
        if menuCompactMode {
            return !collapsedDisplayUUIDs.contains("EXPAND_OVERRIDE_\(uuid)")
        }
        return collapsedDisplayUUIDs.contains(uuid)
    }

    public func toggleDisplayCollapsedInMenu(_ uuid: String) {
        if menuCompactMode {
            let key = "EXPAND_OVERRIDE_\(uuid)"
            if collapsedDisplayUUIDs.contains(key) { collapsedDisplayUUIDs.remove(key) }
            else { collapsedDisplayUUIDs.insert(key) }
        } else {
            if collapsedDisplayUUIDs.contains(uuid) { collapsedDisplayUUIDs.remove(uuid) }
            else { collapsedDisplayUUIDs.insert(uuid) }
        }
    }

    public func changeDisplayModeWithUndo(for display: DisplayDevice, to newMode: DisplayModeItem) throws {
        guard newMode.modeNumber != display.currentMode?.modeNumber else { return }
        if let prev = display.currentMode {
            lastUndoableModeByUUID[display.uuid] = (prev.modeNumber, prev.formattedLabel)
        }
        try topology.backend.setDisplayMode(displayID: display.displayID, modeNumber: newMode.modeNumber)
        topology.refresh()
    }

    public func undoLastModeChange(for display: DisplayDevice) {
        guard let prev = lastUndoableModeByUUID.removeValue(forKey: display.uuid) else { return }
        try? topology.backend.setDisplayMode(displayID: display.displayID, modeNumber: prev.modeNumber)
        topology.refresh()
    }

    @MainActor
    public func flashVisualIdentification(for display: DisplayDevice) {
        osdManager.presentOSD(
            kind: .custom,
            value: 1.0,
            displayID: display.displayID,
            deviceName: display.name,
            customText: "ID #\(display.displayID) · Tag \(display.tagID)",
            iconSymbol: "viewfinder.circle.fill"
        )
    }

    private func handleInterceptedMediaKey(_ keyCode: Int32) {
        let mouseLoc = NSEvent.mouseLocation
        let eligibleOnline = topology.displays.filter { $0.isOnline && !keyboardDisabledUUIDs.contains($0.uuid) }
        let targetDev = eligibleOnline.first(where: { dev in
            return NSScreen.screens.contains { scr in
                let num = scr.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
                return num == dev.displayID && scr.frame.contains(mouseLoc)
            }
        }) ?? eligibleOnline.first(where: \.isMain) ?? eligibleOnline.first

        guard let dev = targetDev else { return }
        let step = 0.0625 // 1/16th chiclet step

        switch keyCode {
        case 2, 3: // Brightness Up / Down
            let cur = brightnessEngine.readBrightness(for: dev)
            let next = min(1.0, max(0.0, cur + (keyCode == 2 ? step : -step)))
            brightnessEngine.setBrightness(
                for: dev,
                value: next,
                ddc: ddc,
                colorManager: colorManager,
                groupEngine: groupEngine,
                topology: topology
            )
            osdManager.recordKeyEvent(keyName: keyCode == 2 ? "BrightnessUp" : "BrightnessDown", displayName: dev.name, value: next)
            Task { @MainActor in
                osdManager.presentOSD(kind: .brightness, value: next, displayID: dev.displayID, deviceName: dev.name)
            }

        case 0, 1: // Volume Up / Down
            let cur = audioManager.state(for: dev.uuid).volume
            let next = min(1.0, max(0.0, cur + (keyCode == 0 ? step : -step)))
            audioManager.setVolume(for: dev, volume: next, ddc: ddc, cec: cec)
            osdManager.recordKeyEvent(keyName: keyCode == 0 ? "VolumeUp" : "VolumeDown", displayName: dev.name, value: next)
            Task { @MainActor in
                osdManager.presentOSD(kind: .volume, value: next, displayID: dev.displayID, deviceName: dev.name)
            }

        case 7: // Mute toggle
            let nextMute = !audioManager.state(for: dev.uuid).isMuted
            audioManager.setMuted(for: dev, muted: nextMute, ddc: ddc, cec: cec)
            osdManager.recordKeyEvent(keyName: "MuteToggle", displayName: dev.name, value: nextMute ? 0 : 1)
            Task { @MainActor in
                osdManager.presentOSD(
                    kind: .mute,
                    value: nextMute ? 0 : audioManager.state(for: dev.uuid).volume,
                    displayID: dev.displayID,
                    deviceName: dev.name,
                    customText: nextMute ? "静音" : "取消静音"
                )
            }
        default:
            break
        }
    }

    // MARK: Persistence

    public func saveConfig() {
        var cfg = HeliosPersistedConfig()
        cfg.launchAtLogin = launchAtLoginManager.isEnabled
        cfg.httpPort = httpPort
        cfg.apiToken = apiToken
        cfg.touchFriendlyMenu = touchFriendlyMenu
        cfg.menuCompactMode = menuCompactMode
        cfg.showInlineHelp = showInlineHelp
        cfg.showNitsInMenu = showNitsInMenu
        cfg.hiddenInMenuUUIDs = hiddenInMenuUUIDs
        cfg.keyboardDisabledUUIDs = keyboardDisabledUUIDs
        cfg.customNitsRangeByUUID = customNitsRangeByUUID
        cfg.autoDisconnectBuiltInOnExternal = topology.autoDisconnectBuiltInOnExternal
        cfg.builtInClosedWithExternal = topology.builtInClosedWithExternal
        cfg.builtInAutoOpened = topology.builtInAutoOpened
        cfg.disableNightShiftInHDR = brightnessEngine.disableNightShiftInHDR
        cfg.osdStyle = osdManager.style
        cfg.groups = groupEngine.groups
        cfg.protectionRules = layoutEngine.protectionRules
        cfg.virtualScreens = virtualManager.definitions
        cfg.networkDevices = networkController.configuredDevices
        cfg.eventHooks = eventHooks
        cfg.kvmPresets = kvmPresets

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(cfg) {
            try? data.write(to: configFileURL, options: .atomic)
        }
    }

    public func loadConfig() {
        guard let data = try? Data(contentsOf: configFileURL),
              let cfg = try? JSONDecoder().decode(HeliosPersistedConfig.self, from: data) else {
            let defaults = HeliosPersistedConfig()
            self.kvmPresets = defaults.kvmPresets
            self.groupEngine.groups = defaults.groups
            return
        }
        self.httpPort = cfg.httpPort
        self.apiToken = cfg.apiToken
        self.touchFriendlyMenu = cfg.touchFriendlyMenu
        self.menuCompactMode = cfg.menuCompactMode
        self.showInlineHelp = cfg.showInlineHelp
        self.showNitsInMenu = cfg.showNitsInMenu
        self.hiddenInMenuUUIDs = cfg.hiddenInMenuUUIDs
        self.keyboardDisabledUUIDs = cfg.keyboardDisabledUUIDs
        self.customNitsRangeByUUID = cfg.customNitsRangeByUUID
        self.topology.autoDisconnectBuiltInOnExternal = cfg.autoDisconnectBuiltInOnExternal
        self.topology.restoreBuiltInMemoryState(
            closedWithExternal: cfg.builtInClosedWithExternal,
            autoOpened: cfg.builtInAutoOpened
        )
        self.brightnessEngine.disableNightShiftInHDR = cfg.disableNightShiftInHDR
        self.osdManager.style = cfg.osdStyle
        self.groupEngine.groups = cfg.groups
        self.layoutEngine.protectionRules = cfg.protectionRules
        self.networkController.configuredDevices = cfg.networkDevices
        self.eventHooks = cfg.eventHooks
        self.kvmPresets = cfg.kvmPresets
    }
}

// MARK: - Unified CLI / URL Scheme / HTTP Command Router

public struct CommandExecutionResult: Equatable, Sendable {
    public let exitCode: Int32
    public let output: String

    public init(exitCode: Int32, output: String) {
        self.exitCode = exitCode
        self.output = output
    }
}

public final class HeliosCommandRouter {
    private unowned let coordinator: HeliosCoordinator
    private let executionLock = NSRecursiveLock()

    public init(coordinator: HeliosCoordinator) {
        self.coordinator = coordinator
    }

    /// Parse CLI-style arguments (`set -nameLike=MateView -brightness=80%`, `get -identifiers`, `perform -disconnectAllButMain`, etc.)
    public static func parseArguments(_ args: [String]) -> (operations: [String], params: [String: String]) {
        var ops: [String] = []
        var params: [String: String] = [:]
        for token in args {
            if token.hasPrefix("-") {
                let stripped = token.drop { $0 == "-" }
                if let eqIdx = stripped.firstIndex(of: "=") {
                    let key = String(stripped[..<eqIdx])
                    let val = String(stripped[stripped.index(after: eqIdx)...])
                    params[key] = val
                } else {
                    params[String(stripped)] = "true"
                }
            } else {
                ops.append(token.lowercased())
            }
        }
        return (ops, params)
    }

    public static func parseNormalizedDouble(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("%"), let pct = Double(s.dropLast()) {
            return pct / 100.0
        }
        return Double(s)
    }

    public static func parseBool(_ raw: String) -> Bool {
        switch raw.lowercased() {
        case "1", "true", "on", "yes": return true
        default: return false
        }
    }

    public func executeURL(_ url: URL) -> CommandExecutionResult {
        // Supports e.g. helios://set?nameLike=Color&connected=off
        var args: [String] = []
        if let host = url.host, !host.isEmpty {
            args.append(host)
        }
        for pathPart in url.pathComponents where pathPart != "/" {
            args.append(pathPart)
        }
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let items = comps.queryItems {
            for item in items where item.name != "x-success" && item.name != "x-error" {
                if let val = item.value {
                    args.append("-\(item.name)=\(val)")
                } else {
                    args.append("-\(item.name)")
                }
            }
        }
        return execute(arguments: args)
    }

    public func execute(arguments: [String]) -> CommandExecutionResult {
        executionLock.lock()
        defer { executionLock.unlock() }

        let (ops, params) = Self.parseArguments(arguments)
        let primaryOp = ops.first ?? "help"

        if let requiredToken = coordinator.apiToken, !requiredToken.isEmpty {
            if params["token"] != requiredToken {
                return CommandExecutionResult(exitCode: 401, output: "Unauthorized: invalid or missing -token parameter.")
            }
        }

        if primaryOp == "help" || params["help"] != nil {
            return CommandExecutionResult(exitCode: 0, output: Self.helpText)
        }

        // Resolve target display if applicable
        let targetDisplay = coordinator.topology.resolveDisplay(
            tagID: params["tagID"].flatMap(Int.init),
            uuid: params["UUID"] ?? params["uuid"],
            displayID: params["displayID"].flatMap(UInt32.init),
            name: params["name"],
            nameLike: params["nameLike"] ?? params["n"],
            mainOnly: params["displayWithMainStatus"] != nil,
            nonMainOnly: params["displayWithNonMainStatus"] != nil
        )

        switch primaryOp {
        case "get":
            return executeGet(params: params, target: targetDisplay)
        case "set":
            return executeSet(params: params, target: targetDisplay)
        case "toggle":
            return executeToggle(params: params, target: targetDisplay)
        case "perform":
            return executePerform(params: params, target: targetDisplay)
        case "create":
            return executeCreate(params: params)
        case "discard":
            return executeDiscard(params: params)
        default:
            return CommandExecutionResult(exitCode: 1, output: "Unknown operation '\(primaryOp)'. Run 'Helios help' for usage.")
        }
    }

    private func executeGet(params: [String: String], target: DisplayDevice?) -> CommandExecutionResult {
        if params["identifiers"] != nil {
            coordinator.topology.refresh()
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = (try? enc.encode(coordinator.topology.displays)) ?? Data()
            return CommandExecutionResult(exitCode: 0, output: String(data: data, encoding: .utf8) ?? "[]")
        }
        if params["sidecarList"] != nil {
            let list = coordinator.streamManager.refreshSidecarDevices()
            let data = (try? JSONEncoder().encode(list)) ?? Data()
            return CommandExecutionResult(exitCode: 0, output: String(data: data, encoding: .utf8) ?? "[]")
        }
        if params["keyboardReport"] != nil {
            return CommandExecutionResult(exitCode: 0, output: coordinator.osdManager.generateKeyboardReport())
        }
        if params["installedColorProfileURLs"] != nil {
            let urls = coordinator.colorManager.iccEngine.listInstalledProfileURLs().map(\.path)
            return CommandExecutionResult(exitCode: 0, output: urls.joined(separator: "\n"))
        }
        if params["nightShift"] != nil {
            return CommandExecutionResult(exitCode: 0, output: coordinator.brightnessEngine.nightShiftEnabled ? "on" : "off")
        }
        if params["trueTone"] != nil {
            return CommandExecutionResult(exitCode: 0, output: coordinator.brightnessEngine.trueToneEnabled ? "on" : "off")
        }
        if params["darkMode"] != nil {
            return CommandExecutionResult(exitCode: 0, output: coordinator.brightnessEngine.darkModeEnabled ? "on" : "off")
        }
        if params["launchAtLogin"] != nil {
            coordinator.refreshLaunchAtLoginStatus()
            return CommandExecutionResult(exitCode: 0, output: coordinator.launchAtLogin ? "on" : "off")
        }
        if params["builtInState"] != nil {
            coordinator.topology.refresh()
            let builtInOnline = coordinator.topology.displays.first(where: { $0.kind == .builtIn })?.isOnline ?? false
            let payload: [String: Bool] = [
                "builtInOnline": builtInOnline,
                "builtInClosedWithExternal": coordinator.topology.builtInClosedWithExternal,
                "builtInAutoOpened": coordinator.topology.builtInAutoOpened
            ]
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            let data = (try? enc.encode(payload)) ?? Data()
            return CommandExecutionResult(exitCode: 0, output: String(data: data, encoding: .utf8) ?? "{}")
        }

        guard let dev = target else {
            return CommandExecutionResult(exitCode: 1, output: "Target display not found.")
        }

        if params["connected"] != nil {
            return CommandExecutionResult(exitCode: 0, output: dev.isOnline ? "on" : "off")
        }
        if params["brightness"] != nil {
            let b = coordinator.brightnessEngine.readBrightness(for: dev)
            return CommandExecutionResult(exitCode: 0, output: String(format: "%.3f", b))
        }
        if params["brightnessNits"] != nil {
            let nits = coordinator.brightnessEngine.currentBrightnessInNits(for: dev)
            return CommandExecutionResult(exitCode: 0, output: String(format: "%.1f", nits))
        }
        if params["volume"] != nil {
            let v = coordinator.audioManager.state(for: dev.uuid).volume
            return CommandExecutionResult(exitCode: 0, output: String(format: "%.3f", v))
        }
        if params["EDIDReport"] != nil {
            return CommandExecutionResult(exitCode: 0, output: coordinator.diagnostics.generateEDIDReport(for: dev))
        }
        if params["DPCDReport"] != nil {
            return CommandExecutionResult(exitCode: 0, output: coordinator.diagnostics.generateDPCDReport(for: dev))
        }
        if params["DSCReport"] != nil {
            return CommandExecutionResult(exitCode: 0, output: coordinator.diagnostics.generateDSCReport(for: dev))
        }
        if params["CECReport"] != nil {
            return CommandExecutionResult(exitCode: 0, output: coordinator.cec.probeCECReport(displayID: dev.displayID))
        }
        if params["displayModeList"] != nil {
            let lines = dev.availableModes.map { "#\($0.modeNumber): \($0.formattedLabel)" }
            return CommandExecutionResult(exitCode: 0, output: lines.joined(separator: "\n"))
        }
        if params["ddcCapabilities"] != nil || params["ddcCapabilitiesString"] != nil {
            let raw = coordinator.ddc.readCapabilitiesString(displayID: dev.displayID) ?? ""
            if params["ddcCapabilitiesString"] != nil {
                return CommandExecutionResult(exitCode: 0, output: raw)
            }
            let parsed = DDCCIController.parseCapabilitiesString(raw)
            let codes = parsed.supportedVCPCodes.map { String(format: "0x%02X", $0) }.joined(separator: ", ")
            return CommandExecutionResult(exitCode: 0, output: "Model: \(parsed.modelName ?? "Unknown")\nSupported VCP: \(codes)")
        }
        if params["ddc"] != nil, let vcpStr = params["vcp"], let vcp = DDCVCPCode.from(specifier: vcpStr) {
            if let res = coordinator.ddc.getVCP(displayID: dev.displayID, vcp: vcp) {
                return CommandExecutionResult(exitCode: 0, output: "\(res.currentValue)/\(res.maxValue)")
            }
            return CommandExecutionResult(exitCode: 1, output: "DDC read failed.")
        }

        return CommandExecutionResult(exitCode: 0, output: "\(dev.name) (\(dev.uuid)) - \(dev.isOnline ? "online" : "offline")")
    }

    private func executeSet(params: [String: String], target: DisplayDevice?) -> CommandExecutionResult {
        if let ns = params["nightShift"] {
            coordinator.brightnessEngine.setNightShift(enabled: Self.parseBool(ns))
            return CommandExecutionResult(exitCode: 0, output: "OK")
        }
        if let nsv = params["nightShiftValue"], let val = Self.parseNormalizedDouble(nsv) {
            coordinator.brightnessEngine.setNightShiftStrength(val)
            return CommandExecutionResult(exitCode: 0, output: "OK")
        }
        if let tt = params["trueTone"] {
            coordinator.brightnessEngine.setTrueTone(enabled: Self.parseBool(tt))
            return CommandExecutionResult(exitCode: 0, output: "OK")
        }
        if let dm = params["darkMode"] {
            coordinator.brightnessEngine.setDarkMode(enabled: Self.parseBool(dm))
            return CommandExecutionResult(exitCode: 0, output: "OK")
        }
        if let lal = params["launchAtLogin"] {
            let ok = coordinator.setLaunchAtLogin(Self.parseBool(lal))
            return CommandExecutionResult(exitCode: ok ? 0 : 1, output: ok ? "OK" : "Failed to update launchAtLogin")
        }
        if let logo = params["appleLogoBrightness"], let val = Self.parseNormalizedDouble(logo) {
            coordinator.brightnessEngine.setAppleLogoBrightness(val)
            return CommandExecutionResult(exitCode: 0, output: "OK")
        }

        guard let dev = target else {
            return CommandExecutionResult(exitCode: 1, output: "Target display not found.")
        }

        do {
            if let connStr = params["connected"] {
                try coordinator.topology.setConnected(selector: dev.uuid, connected: Self.parseBool(connStr))
            }
            if let bStr = params["brightness"], let bVal = Self.parseNormalizedDouble(bStr) {
                let isOffset = params["offset"] != nil
                let finalVal = isOffset ? (coordinator.brightnessEngine.readBrightness(for: dev) + bVal) : bVal
                coordinator.brightnessEngine.setBrightness(
                    for: dev,
                    value: finalVal,
                    ddc: coordinator.ddc,
                    colorManager: coordinator.colorManager,
                    groupEngine: coordinator.groupEngine,
                    topology: coordinator.topology
                )
            }
            if let nitsStr = params["brightnessNits"], let nits = Double(nitsStr) {
                coordinator.brightnessEngine.setBrightnessInNits(
                    for: dev,
                    targetNits: nits,
                    ddc: coordinator.ddc,
                    colorManager: coordinator.colorManager
                )
            }
            if let vStr = params["volume"], let vVal = Self.parseNormalizedDouble(vStr) {
                coordinator.audioManager.setVolume(for: dev, volume: vVal, ddc: coordinator.ddc, cec: coordinator.cec)
            }
            if let mStr = params["mute"] {
                coordinator.audioManager.setMuted(for: dev, muted: Self.parseBool(mStr), ddc: coordinator.ddc, cec: coordinator.cec)
            }
            if let resStr = params["resolution"] {
                let parts = resStr.lowercased().split(separator: "x")
                if parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) {
                    let hidpi = params["hiDPI"].map(Self.parseBool)
                    let rate = params["refreshRate"].flatMap { Double($0.replacingOccurrences(of: "Hz", with: "", options: .caseInsensitive)) }
                    try coordinator.topology.selectMode(for: dev, width: w, height: h, hiDPI: hidpi, refreshRate: rate)
                }
            } else if let rateStr = params["refreshRate"],
                      let rate = Double(rateStr.replacingOccurrences(of: "Hz", with: "", options: .caseInsensitive)) {
                try coordinator.topology.selectMode(for: dev, refreshRate: rate)
            } else if let notchStr = params["notch"] {
                try coordinator.topology.selectMode(for: dev, notchEnabled: Self.parseBool(notchStr))
            }

            if let rotStr = params["rotation"], let deg = Int(rotStr) {
                try coordinator.topology.setRotation(for: dev, degrees: deg, isOffset: params["offset"] != nil)
            }
            if let hdrStr = params["hdr"] {
                try coordinator.topology.setHDR(for: dev, enabled: Self.parseBool(hdrStr))
            }
            if let mainStr = params["main"], Self.parseBool(mainStr) {
                try coordinator.topology.setMain(for: dev)
            }
            if let ditherStr = params["gpuDithering"] {
                coordinator.colorManager.setGPUDithering(for: dev, enabled: Self.parseBool(ditherStr))
            }
            if params["bassGain"] != nil || params["midGain"] != nil || params["trebleGain"] != nil {
                let st = coordinator.audioManager.state(for: dev.uuid)
                let b = params["bassGain"].flatMap(Double.init) ?? st.bassGainDB
                let m = params["midGain"].flatMap(Double.init) ?? st.midGainDB
                let tr = params["trebleGain"].flatMap(Double.init) ?? st.trebleGainDB
                coordinator.audioManager.setEqualizer(for: dev, bassDB: b, midDB: m, trebleDB: tr)
            }
            if let lutPath = params["importLUT"] {
                let text = try String(contentsOfFile: lutPath, encoding: .utf8)
                let lut = try CubeLUT.parse(cubeText: text)
                let iccData = ICCProfileEngine.buildICCProfileData(description: "Helios LUT - \(lut.title)", lut: lut)
                let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("Helios-CLI-LUT-\(dev.uuid).icc")
                try iccData.write(to: outURL)
                _ = coordinator.colorManager.iccEngine.applyProfile(url: outURL, to: dev.uuid)
            }
            for (cliKey, filterKey) in [
                ("filterSharpenLuminance", "sharpenLuminance"),
                ("filterGaussianBlur", "gaussianBlur"),
                ("filterSepia", "sepia"),
                ("filterMonochrome", "monochrome")
            ] {
                if let rawVal = params[cliKey] {
                    let numVal = Self.parseNormalizedDouble(rawVal) ?? (Self.parseBool(rawVal) ? 1.0 : 0.0)
                    coordinator.colorManager.setFilterValue(displayUUID: dev.uuid, filterName: filterKey, value: numVal, display: dev)
                }
            }
            if let xdrStr = params["brightnessUpscaling"] ?? params["xdrUpscaling"] {
                let flag = Self.parseBool(xdrStr)
                Task { @MainActor in
                    coordinator.brightnessEngine.setXDRBrightnessUpscaling(for: dev, enabled: flag)
                }
            }
            if params["ddc"] != nil, let vcpStr = params["vcp"], let vcp = DDCVCPCode.from(specifier: vcpStr),
               let valStr = params["value"], let val = UInt16(valStr) {
                let ok = coordinator.ddc.setVCP(displayID: dev.displayID, vcp: vcp, value: val)
                if !ok { return CommandExecutionResult(exitCode: 1, output: "DDC write failed.") }
            }
            if let moveDirStr = params["moveTo"], let dir = AdaptiveAnchorDirection(rawValue: moveDirStr) {
                let targetRef = coordinator.topology.resolveDisplay(
                    tagID: params["targetTagID"].flatMap(Int.init),
                    uuid: params["targetUUID"],
                    displayID: params["targetDisplayID"].flatMap(UInt32.init),
                    name: params["targetName"],
                    nameLike: params["targetNameLike"]
                )
                if let anchorTarget = targetRef {
                    try coordinator.layoutEngine.moveDisplay(dev, relativeTo: anchorTarget, direction: dir, topology: coordinator.topology)
                }
            }
            return CommandExecutionResult(exitCode: 0, output: "OK")
        } catch {
            return CommandExecutionResult(exitCode: 1, output: error.localizedDescription)
        }
    }

    private func executeToggle(params: [String: String], target: DisplayDevice?) -> CommandExecutionResult {
        if params["nightShift"] != nil {
            coordinator.brightnessEngine.setNightShift(enabled: !coordinator.brightnessEngine.nightShiftEnabled)
            return CommandExecutionResult(exitCode: 0, output: "OK")
        }
        if params["trueTone"] != nil {
            coordinator.brightnessEngine.setTrueTone(enabled: !coordinator.brightnessEngine.trueToneEnabled)
            return CommandExecutionResult(exitCode: 0, output: "OK")
        }
        if params["darkMode"] != nil {
            coordinator.brightnessEngine.setDarkMode(enabled: !coordinator.brightnessEngine.darkModeEnabled)
            return CommandExecutionResult(exitCode: 0, output: "OK")
        }
        if params["launchAtLogin"] != nil {
            let next = !coordinator.launchAtLoginManager.isEnabled
            let ok = coordinator.setLaunchAtLogin(next)
            return CommandExecutionResult(exitCode: ok ? 0 : 1, output: ok ? "OK" : "Failed to toggle launchAtLogin")
        }
        guard let dev = target else {
            return CommandExecutionResult(exitCode: 1, output: "Target display not found.")
        }
        do {
            if params["connected"] != nil {
                try coordinator.topology.setConnected(selector: dev.uuid, connected: !dev.isOnline)
            }
            if params["mute"] != nil {
                let next = !coordinator.audioManager.state(for: dev.uuid).isMuted
                coordinator.audioManager.setMuted(for: dev, muted: next, ddc: coordinator.ddc, cec: coordinator.cec)
            }
            return CommandExecutionResult(exitCode: 0, output: "OK")
        } catch {
            return CommandExecutionResult(exitCode: 1, output: error.localizedDescription)
        }
    }

    private func executePerform(params: [String: String], target: DisplayDevice?) -> CommandExecutionResult {
        do {
            if params["disconnectAllButMain"] != nil {
                try coordinator.topology.disconnectAllButMain()
                return CommandExecutionResult(exitCode: 0, output: "OK")
            }
            if params["connectAllDisplays"] != nil {
                coordinator.topology.connectAllDisplays()
                return CommandExecutionResult(exitCode: 0, output: "OK")
            }
            if params["swapIdenticalDisplays"] != nil {
                try coordinator.layoutEngine.swapIdenticalDisplays(topology: coordinator.topology)
                return CommandExecutionResult(exitCode: 0, output: "OK")
            }
            if params["reconfigure"] != nil {
                coordinator.topology.refresh()
                return CommandExecutionResult(exitCode: 0, output: "OK")
            }
            if let sceneName = params["kvmScene"],
               let preset = coordinator.kvmPresets.first(where: { $0.name.localizedCaseInsensitiveContains(sceneName) }) {
                coordinator.applyKVMScene(preset)
                return CommandExecutionResult(exitCode: 0, output: "Applied KVM Scene: \(preset.name)")
            }

            guard let dev = target else {
                return CommandExecutionResult(exitCode: 1, output: "Target display not found.")
            }

            if params["standardFramebuffer"] != nil {
                coordinator.colorManager.setFramebufferRemap(for: dev, mode: .standard)
            } else if params["grayscaleFramebuffer"] != nil {
                coordinator.colorManager.setFramebufferRemap(for: dev, mode: .grayscale)
            } else if params["invertedFramebuffer"] != nil {
                coordinator.colorManager.setFramebufferRemap(for: dev, mode: .inverted)
            } else if params["invertedGrayscaleFramebuffer"] != nil {
                coordinator.colorManager.setFramebufferRemap(for: dev, mode: .invertedGrayscale)
            } else if params["resetColorAdjustments"] != nil {
                coordinator.colorManager.resetColorAdjustments(for: dev)
            } else if params["colorProfileReset"] != nil {
                coordinator.colorManager.iccEngine.resetProfileToFactory(displayUUID: dev.uuid)
            } else if params["resetVMM7100"] != nil {
                _ = coordinator.diagnostics.resetVMM7100Adapter(for: dev)
            } else if params["hardwarePowerOff"] != nil {
                _ = coordinator.powerOffDisplaySafely(dev)
            } else if let cecSpec = params["sendCEC"], let action = CECCommandAction.parse(cecSpec) {
                let dest = params["CECAddress"].map(CECLogicalAddress.from) ?? .tv
                let ok = coordinator.cec.sendCEC(displayID: dev.displayID, action: action, destination: dest)
                return CommandExecutionResult(exitCode: ok ? 0 : 1, output: ok ? "CEC Sent" : "CEC Failed")
            } else if let osdValStr = params["osd"] {
                let val = Self.parseNormalizedDouble(osdValStr) ?? 0.5
                Task { @MainActor in
                    coordinator.osdManager.presentOSD(
                        kind: .brightness,
                        value: val,
                        displayID: dev.displayID,
                        deviceName: dev.name,
                        customText: params["specifier"]
                    )
                }
            }
            return CommandExecutionResult(exitCode: 0, output: "OK")
        } catch {
            return CommandExecutionResult(exitCode: 1, output: error.localizedDescription)
        }
    }

    private func executeCreate(params: [String: String]) -> CommandExecutionResult {
        let name = params["virtualScreenName"] ?? params["name"] ?? "Helios Virtual Screen"
        let aw = params["aspectWidth"].flatMap(Int.init) ?? 16
        let ah = params["aspectHeight"].flatMap(Int.init) ?? 9
        let hidpi = params["virtualScreenHiDPI"].map(Self.parseBool) ?? true
        let resList = params["resolutionList"]?.split(separator: ",").map(String.init) ?? ["3840x2160", "2560x1440", "1920x1080"]
        let def = VirtualScreenDefinition(
            name: name,
            aspectWidth: aw,
            aspectHeight: ah,
            hiDPI: hidpi,
            useCustomResolutionList: params["resolutionList"] != nil,
            customResolutions: resList
        )
        do {
            let created = try coordinator.virtualManager.createVirtualScreen(def, connectImmediately: true)
            let did = coordinator.virtualManager.activeDisplayIDsByDefID[created.id] ?? 0
            coordinator.topology.refresh()
            return CommandExecutionResult(exitCode: 0, output: "Created VirtualScreen '\(created.name)' (displayID=\(did), id=\(created.id.uuidString))")
        } catch {
            return CommandExecutionResult(exitCode: 1, output: error.localizedDescription)
        }
    }

    private func executeDiscard(params: [String: String]) -> CommandExecutionResult {
        if let name = params["name"] ?? params["virtualScreenName"] {
            let matches = coordinator.virtualManager.definitions.filter { $0.name.localizedCaseInsensitiveContains(name) }
            for m in matches {
                coordinator.virtualManager.discardVirtualScreen(id: m.id, topology: coordinator.topology)
            }
            return CommandExecutionResult(exitCode: 0, output: "Discarded \(matches.count) virtual screen(s).")
        }
        coordinator.virtualManager.discardAll(topology: coordinator.topology)
        return CommandExecutionResult(exitCode: 0, output: "Discarded all virtual screens.")
    }

    public static let helpText = """
    Helios Display Engine - CLI & Automation Reference

    Usage:
      Helios <operation> [-parameter=value ...]

    Operations:
      get | set | toggle | perform | create | discard | help

    Examples:
      Helios get -identifiers
      Helios get -launchAtLogin
      Helios set -launchAtLogin=on
      Helios set -nameLike="Color LCD" -connected=off
      Helios set -tagID=2 -connected=on
      Helios set -nameLike=MateView -brightness=80%
      Helios set -nameLike=MateView -ddc -vcp=inputSelect -value=27
      Helios perform -nameLike=MateView -grayscaleFramebuffer
      Helios perform -disconnectAllButMain
      Helios perform -connectAllDisplays
      Helios perform -kvmScene="外接独显"
      Helios create -type=VirtualScreen -virtualScreenName="Helios 4K" -resolutionList=3840x2160,1920x1080
      Helios discard -name="Helios 4K"
      Helios get -nameLike=MateView -EDIDReport
    """
}

// MARK: - Lightweight Local HTTP Integration Server (NWListener)

public final class HeliosHTTPServer {
    public let port: UInt16
    private var listener: NWListener?
    private let handler: ([String]) -> (Int, String)
    private let queue = DispatchQueue(label: "com.helios.httpserver", qos: .utility)

    public init(port: UInt16 = 55778, handler: @escaping ([String]) -> (Int, String)) {
        self.port = port
        self.handler = handler
    }

    public func start() {
        guard let nwPort = NWEndpoint.Port(rawValue: port),
              let nwListener = try? NWListener(using: .tcp, on: nwPort) else {
            return
        }
        nwListener.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }
        nwListener.start(queue: queue)
        self.listener = nwListener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self = self, let data = data, let reqText = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }
            let firstLine = reqText.components(separatedBy: "\r\n").first ?? "GET /help HTTP/1.1"
            let tokens = firstLine.split(separator: " ")
            let rawPath = tokens.count >= 2 ? String(tokens[1]) : "/help"

            let args = Self.parseHTTPPathToCLIArgs(rawPath)
            let sendResponse: ((Int, String)) -> Void = { execBox in
                let statusText = execBox.0 == 200 ? "200 OK" : (execBox.0 == 401 ? "401 Unauthorized" : "400 Bad Request")
                let bodyBytes = Array(execBox.1.utf8)
                let header = "HTTP/1.1 \(statusText)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(bodyBytes.count)\r\nConnection: close\r\n\r\n"
                var respData = Data(header.utf8)
                respData.append(contentsOf: bodyBytes)

                conn.send(content: respData, completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }

            if NSApp?.isRunning == true {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else {
                        conn.cancel()
                        return
                    }
                    sendResponse(self.handler(args))
                }
            } else {
                sendResponse(self.handler(args))
            }
        }
    }

    public static func parseHTTPPathToCLIArgs(_ rawPath: String) -> [String] {
        guard let comps = URLComponents(string: "http://localhost\(rawPath)") else {
            return ["help"]
        }
        var args = comps.path.split(separator: "/").map(String.init)
        if args.first == "command" {
            args.removeFirst()
        }
        if args.isEmpty { args.append("get") }
        for item in comps.queryItems ?? [] {
            if let v = item.value, !v.isEmpty {
                args.append("-\(item.name)=\(v)")
            } else {
                args.append("-\(item.name)")
            }
        }
        return args
    }
}

// MARK: - macOS Shortcuts (AppIntents) Integration

public struct ToggleBuiltInDisplayIntent: AppIntent {
    public static var title: LocalizedStringResource = "切换 Mac 内置屏幕连接 (开盖息屏)"
    public static var description = IntentDescription("使用 Helios 软断开或恢复 MacBook 内置屏幕。")

    @Parameter(title: "连接状态 (开启=点亮, 关闭=息屏)")
    public var connected: Bool

    public init() {
        self.connected = false
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let res = await MainActor.run { () -> String in
            let coord = HeliosCoordinator.shared
            coord.topology.refresh()
            guard let builtIn = coord.topology.displays.first(where: { $0.kind == .builtIn }) else {
                return "未检测到内置显示屏"
            }
            do {
                try coord.topology.setConnected(selector: builtIn.uuid, connected: connected)
                return connected ? "已恢复点亮内置屏幕" : "已安全断开内置屏幕"
            } catch {
                return error.localizedDescription
            }
        }
        return .result(value: res)
    }
}
