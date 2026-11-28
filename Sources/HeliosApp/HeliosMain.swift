import Foundation
import AppKit
import SwiftUI
import HeliosKit
import CHeliosBridge

@main
struct HeliosApplicationMain {
    static func main() {
        let rawArgs = Array(CommandLine.arguments.dropFirst()).filter {
            !$0.hasPrefix("-psn_") && !$0.hasPrefix("-NSDocumentRevisionsDebugMode")
        }

        if !rawArgs.isEmpty {
            runCLIMode(arguments: rawArgs)
            return
        }

        // Prevent duplicate menu-bar instances when launched multiple times
        let myPID = ProcessInfo.processInfo.processIdentifier
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: LaunchAtLoginManager.bundleIdentifier)
            .filter { $0.processIdentifier != myPID && !$0.isTerminated }
        if let running = existing.first {
            running.activate()
            return
        }

        let app = NSApplication.shared
        let delegate = HeliosAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private static func runCLIMode(arguments: [String]) {
        if let previewDirArg = arguments.first(where: { $0.hasPrefix("--render-previews-dir=") }) {
            let outDir = String(previewDirArg.dropFirst("--render-previews-dir=".count))
            MainActor.assumeIsolated {
                renderAllPreviews(toDirectory: outDir)
            }
            Foundation.exit(0)
        }
        if let previewArg = arguments.first(where: { $0.hasPrefix("--render-menu-preview=") }) {
            let outPath = String(previewArg.dropFirst("--render-menu-preview=".count))
            MainActor.assumeIsolated {
                renderMenuPreviewPNG(to: outPath)
            }
            Foundation.exit(0)
        }

        let cfg = HeliosCoordinator.shared
        let port = cfg.httpPort
        if let forwarded = tryForwardToRunningDaemon(arguments: arguments, port: port) {
            print(forwarded.output)
            Foundation.exit(forwarded.exitCode)
        }

        let result = cfg.commandRouter.execute(arguments: arguments)
        print(result.output)
        Foundation.exit(result.exitCode)
    }

    private static func tryForwardToRunningDaemon(arguments: [String], port: UInt16) -> CommandExecutionResult? {
        let (ops, params) = HeliosCommandRouter.parseArguments(arguments)
        guard let op = ops.first else { return nil }
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.port = Int(port)
        comps.path = "/command/\(op)"
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return nil }

        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var result: CommandExecutionResult?
        }
        let box = Box()
        var req = URLRequest(url: url, timeoutInterval: 0.6)
        req.httpMethod = "GET"

        URLSession.shared.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            guard err == nil, let http = resp as? HTTPURLResponse, let data = data else { return }
            let text = String(data: data, encoding: .utf8) ?? ""
            box.result = CommandExecutionResult(exitCode: http.statusCode == 200 ? 0 : 1, output: text)
        }.resume()

        _ = sem.wait(timeout: .now() + 0.8)
        return box.result
    }

    @MainActor
    private static func saveWindowRetinaSnapshot<V: View>(
        _ view: V,
        width: CGFloat,
        fixedHeight: CGFloat? = nil,
        dark: Bool = true,
        titledWindowChrome: Bool = false,
        to path: String
    ) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)

        let scheme: ColorScheme = dark ? .dark : .light
        let wrapped = view.environment(\.colorScheme, scheme)
        let hosting = NSHostingView(rootView: wrapped)
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)

        let fitting = hosting.fittingSize
        let targetHeight = fixedHeight ?? max(200, fitting.height)
        let targetSize = NSSize(width: width, height: targetHeight)
        hosting.frame = NSRect(origin: .zero, size: targetSize)
        hosting.layoutSubtreeIfNeeded()

        // Create clean studio backdrop window directly underneath so macOS glass materials blur a rich gradient instead of desktop text!
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1920, height: 1200)
        let backdropWin = NSWindow(
            contentRect: screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        backdropWin.level = .floating
        backdropWin.isOpaque = true
        let bgView = NSView(frame: NSRect(origin: .zero, size: screenFrame.size))
        bgView.wantsLayer = true
        let grad = CAGradientLayer()
        grad.frame = bgView.bounds
        if dark {
            grad.colors = [
                NSColor(calibratedRed: 0.07, green: 0.09, blue: 0.15, alpha: 1.0).cgColor,
                NSColor(calibratedRed: 0.14, green: 0.09, blue: 0.12, alpha: 1.0).cgColor
            ]
        } else {
            grad.colors = [
                NSColor(calibratedRed: 0.90, green: 0.93, blue: 0.98, alpha: 1.0).cgColor,
                NSColor(calibratedRed: 0.97, green: 0.92, blue: 0.89, alpha: 1.0).cgColor
            ]
        }
        grad.startPoint = CGPoint(x: 0, y: 1)
        grad.endPoint = CGPoint(x: 1, y: 0)
        bgView.layer?.addSublayer(grad)
        backdropWin.contentView = bgView
        backdropWin.orderFrontRegardless()

        let style: NSWindow.StyleMask = titledWindowChrome
            ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            : [.borderless]

        let winOrigin = NSPoint(
            x: screenFrame.midX - targetSize.width / 2.0,
            y: screenFrame.midY - targetSize.height / 2.0
        )
        let win = NSWindow(
            contentRect: NSRect(origin: winOrigin, size: targetSize),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if titledWindowChrome {
            win.title = "Helios Studio"
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
        } else {
            win.isOpaque = false
            win.backgroundColor = .clear
        }
        win.hasShadow = true
        win.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        win.contentView = hosting
        win.makeKeyAndOrderFront(nil)

        // Spin RunLoop briefly so SwiftUI GeometryReaders, async onAppear reports, and WindowServer Retina backing settle cleanly!
        RunLoop.main.run(until: Date().addingTimeInterval(0.22))
        if fixedHeight == nil {
            let updatedFit = hosting.fittingSize
            if abs(updatedFit.height - targetSize.height) > 2 {
                let adjusted = NSSize(width: width, height: max(180, updatedFit.height))
                win.setContentSize(adjusted)
                hosting.frame = NSRect(origin: .zero, size: adjusted)
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            }
        }

        var wrotePNG = false
        if let cgImg = ODCaptureWindowRetinaImage(UInt32(win.windowNumber))?.takeRetainedValue() {
            let bmp = NSBitmapImageRep(cgImage: cgImg)
            if let png = bmp.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
                wrotePNG = true
            }
        }

        if !wrotePNG, let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
        }

        win.orderOut(nil)
        backdropWin.orderOut(nil)
    }

    @MainActor
    private static func renderAllPreviews(toDirectory dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let coord = HeliosCoordinator.shared
        coord.topology.refresh()

        // Create 1 sample virtual screen temporarily during studio-virtual-streams capture so the card looks rich & realistic!
        let savedCompact = coord.menuCompactMode
        let savedCollapsed = coord.collapsedDisplayUUIDs
        coord.collapsedDisplayUUIDs.removeAll()

        // 1 & 2: Expanded Menu (Dark & Light)
        coord.menuCompactMode = false
        saveWindowRetinaSnapshot(
            HeliosMenuBarPopoverView(coordinator: coord, onOpenDashboard: {}),
            width: 328, dark: true, titledWindowChrome: false,
            to: "\(dir)/menu-expanded-dark.png"
        )
        saveWindowRetinaSnapshot(
            HeliosMenuBarPopoverView(coordinator: coord, onOpenDashboard: {}),
            width: 328, dark: false, titledWindowChrome: false,
            to: "\(dir)/menu-expanded-light.png"
        )

        // 3 & 4: Compact Menu (Dark & Light)
        coord.menuCompactMode = true
        saveWindowRetinaSnapshot(
            HeliosMenuBarPopoverView(coordinator: coord, onOpenDashboard: {}),
            width: 328, dark: true, titledWindowChrome: false,
            to: "\(dir)/menu-compact-dark.png"
        )
        saveWindowRetinaSnapshot(
            HeliosMenuBarPopoverView(coordinator: coord, onOpenDashboard: {}),
            width: 328, dark: false, titledWindowChrome: false,
            to: "\(dir)/menu-compact-light.png"
        )

        // 5 & 6: Menu Inline Submenus (KVM Scenes & Driverless Audio 3-Band EQ)
        coord.menuCompactMode = false
        saveWindowRetinaSnapshot(
            HeliosMenuBarPopoverView(coordinator: coord, onOpenDashboard: {}, initialSubmenuKey: "kvm"),
            width: 328, dark: true, titledWindowChrome: false,
            to: "\(dir)/menu-submenu-kvm.png"
        )
        saveWindowRetinaSnapshot(
            HeliosMenuBarPopoverView(coordinator: coord, onOpenDashboard: {}, initialSubmenuKey: "eq"),
            width: 328, dark: true, titledWindowChrome: false,
            to: "\(dir)/menu-submenu-eq.png"
        )

        // 7 & 8: Helios Studio — Display Studio (Dark & Light)
        saveWindowRetinaSnapshot(
            HeliosDashboardWindowView(coordinator: coord, initialWorkspace: .displayStudio),
            width: 1080, fixedHeight: 740, dark: true, titledWindowChrome: true,
            to: "\(dir)/studio-display-dark.png"
        )
        saveWindowRetinaSnapshot(
            HeliosDashboardWindowView(coordinator: coord, initialWorkspace: .displayStudio),
            width: 1080, fixedHeight: 740, dark: false, titledWindowChrome: true,
            to: "\(dir)/studio-display-light.png"
        )

        // 9: Helios Studio — Virtual Screens & Streaming
        saveWindowRetinaSnapshot(
            HeliosDashboardWindowView(coordinator: coord, initialWorkspace: .virtualAndStreams),
            width: 1080, fixedHeight: 720, dark: true, titledWindowChrome: true,
            to: "\(dir)/studio-virtual-streams.png"
        )

        // 10: Helios Studio — Scenes, Nits Group Sync & Automation
        saveWindowRetinaSnapshot(
            HeliosDashboardWindowView(coordinator: coord, initialWorkspace: .scenesAndAutomation),
            width: 1080, fixedHeight: 720, dark: true, titledWindowChrome: true,
            to: "\(dir)/studio-scenes-automation.png"
        )

        // 11: Helios Studio — Hardware Lab (Live EDID / DPCD / CLI Terminal)
        ConsoleLogger.shared.log(.info, category: "EDID", "已通过 IOAVService 读取 MateView 256 字节硬件原始 EDID (HWV 0x6E22)")
        ConsoleLogger.shared.log(.info, category: "DPCD", "检测到 HBR2 5.40 Gbps/lane × 4 通道活跃链路")
        ConsoleLogger.shared.log(.info, category: "BlackoutGuard", "内建显示屏处于软断开待命状态，热插拔守护已激活")
        saveWindowRetinaSnapshot(
            HeliosDashboardWindowView(coordinator: coord, initialWorkspace: .hardwareLab),
            width: 1080, fixedHeight: 720, dark: true, titledWindowChrome: true,
            to: "\(dir)/studio-hardware-lab.png"
        )

        coord.menuCompactMode = savedCompact
        coord.collapsedDisplayUUIDs = savedCollapsed
    }

    @MainActor
    private static func renderMenuPreviewPNG(to path: String) {
        let coord = HeliosCoordinator.shared
        coord.topology.refresh()
        saveWindowRetinaSnapshot(HeliosMenuBarPopoverView(coordinator: coord, onOpenDashboard: {}), width: 328, dark: false, titledWindowChrome: false, to: path)
    }
}

// MARK: - Custom Top-Anchored Control-Center Panel (Replaces Fragile Transient NSPopover!)

final class HeliosMenuBarFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - AppKit Menu Bar, Floating Panel & Settings Window Delegate

@MainActor
final class HeliosAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var menuPanel: HeliosMenuBarFloatingPanel?
    private var menuHostingView: NSHostingView<HeliosMenuBarPopoverView>?
    private var anchoredTopY: CGFloat = 800
    private var maxAllowedHeight: CGFloat = 780
    private var currentVisibleCardHeight: CGFloat = 300
    private var deferredShrinkWork: DispatchWorkItem?
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var dashboardWindow: NSWindow?
    private let coordinator = HeliosCoordinator.shared
    private var escapeBackHandler: (() -> Bool)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )

        coordinator.registerSystemObserversAndServer()
        coordinator.refreshLaunchAtLoginStatus()
        setupApplicationMainMenu()
        setupStatusBarItem()
        setupFloatingMenuPanel()
        ConsoleLogger.shared.log(.info, category: "Lifecycle", "Helios 已启动 (HTTP API 端口: \(coordinator.httpPort))")
    }

    private func setupApplicationMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 Helios", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "应用系统设置...", action: #selector(openSystemSettingsWindow), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Helios", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Helios", action: #selector(quitApp), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openDashboardWindow()
        } else {
            dashboardWindow?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        if let closedWin = notification.object as? NSWindow, closedWin === dashboardWindow {
            // Cleanly return to menu-bar-only accessory mode so no orphan Dock icon stays behind!
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "sun.max.circle.fill", accessibilityDescription: "Helios")
            button.image?.isTemplate = true
            button.action = #selector(handleStatusBarClick(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    private func setupFloatingMenuPanel() {
        let panelWidth: CGFloat = 356 // 328pt card + 14pt*2 shadow margin
        let panel = HeliosMenuBarFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 740),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Shadow is drawn directly by SwiftUI on the rounded card so Metal animates it at 120fps without ghost window shadows!
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let rootView = HeliosMenuBarPopoverView(
            coordinator: coordinator,
            onOpenDashboard: { [weak self] in
                self?.closeMenuPanel()
                self?.openDashboardWindow()
            },
            onOpenSystemSettings: { [weak self] in
                self?.closeMenuPanel()
                self?.openSystemSettingsWindow()
            },
            onPreferredHeightChange: { [weak self] newCardHeight in
                self?.handleVisibleCardHeightChange(newCardHeight)
            },
            registerEscapeHandler: { [weak self] handler in
                self?.escapeBackHandler = handler
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(x: 0, y: 0, width: panelWidth, height: 740)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.menuPanel = panel
        self.menuHostingView = hosting
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            closeMenuPanel()
            coordinator.refreshLaunchAtLoginStatus()
            let menu = NSMenu()
            menu.addItem(withTitle: "打开 Helios 工作台...", action: #selector(openDashboardWindow), keyEquivalent: "")
            menu.addItem(withTitle: "应用系统设置...", action: #selector(openSystemSettingsWindow), keyEquivalent: ",")
            menu.addItem(.separator())
            let launchItem = NSMenuItem(title: "开机自动启动", action: #selector(toggleLaunchAtLoginFromMenu), keyEquivalent: "")
            launchItem.state = coordinator.launchAtLogin ? .on : .off
            menu.addItem(launchItem)
            menu.addItem(.separator())
            menu.addItem(withTitle: "仅保留主屏 (开盖息屏)", action: #selector(quickDisconnectAllButMain), keyEquivalent: "d")
            menu.addItem(withTitle: "恢复连接所有屏幕", action: #selector(quickConnectAll), keyEquivalent: "r")
            menu.addItem(.separator())
            menu.addItem(withTitle: "退出 Helios", action: #selector(quitApp), keyEquivalent: "q")
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }

        if menuPanel?.isVisible == true {
            closeMenuPanel()
        } else {
            showMenuPanel()
        }
    }

    private func showMenuPanel() {
        guard let panel = menuPanel, let hosting = menuHostingView, let button = statusItem.button else { return }
        coordinator.topology.refresh()
        coordinator.refreshLaunchAtLoginStatus()
        deferredShrinkWork?.cancel()

        let btnRectInWindow = button.convert(button.bounds, to: nil)
        let btnScreenRect = button.window?.convertToScreen(btnRectInWindow)
            ?? NSRect(x: (NSScreen.main?.frame.maxX ?? 1400) - 360, y: (NSScreen.main?.visibleFrame.maxY ?? 900), width: 28, height: 24)
        let screen = button.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)

        let panelWidth: CGFloat = 356
        self.anchoredTopY = btnScreenRect.minY - 2
        self.maxAllowedHeight = max(360, anchoredTopY - visFrame.minY - 8)

        hosting.layoutSubtreeIfNeeded()
        let fittedH = min(maxAllowedHeight, max(200, ceil(hosting.fittingSize.height)))
        self.currentVisibleCardHeight = max(180, fittedH - 24)
        let posX = min(visFrame.maxX - panelWidth + 6, max(visFrame.minX - 6, round(btnScreenRect.midX - panelWidth / 2)))
        let posY = anchoredTopY - fittedH

        panel.setFrame(NSRect(x: posX, y: posY, width: panelWidth, height: fittedH), display: true, animate: false)
        button.highlight(true)
        panel.makeKeyAndOrderFront(nil)
        installDismissMonitors()
    }

    /// Key trick eliminating AppKit top-edge window bounce:
    /// - When expanding: immediately enlarge transparent NSPanel downward (`animate: false`) BEFORE SwiftUI springs open at 120fps.
    /// - When folding up: keep transparent NSPanel canvas steady while SwiftUI folds the card upward at 120fps with top pinned at y=0,
    ///   then trim the unused transparent bottom region cleanly once the fold settles!
    private func handleVisibleCardHeightChange(_ newCardHeight: CGFloat) {
        guard let panel = menuPanel, panel.isVisible else { return }
        currentVisibleCardHeight = newCardHeight
        let neededPanelH = min(maxAllowedHeight, max(200, ceil(newCardHeight + 26)))
        deferredShrinkWork?.cancel()

        if neededPanelH > panel.frame.height + 1.0 {
            // Expanding: grow canvas downward immediately without moving anchoredTopY!
            let expandedFrame = NSRect(
                x: panel.frame.origin.x,
                y: anchoredTopY - neededPanelH,
                width: panel.frame.width,
                height: neededPanelH
            )
            panel.setFrame(expandedFrame, display: true, animate: false)
        } else if neededPanelH < panel.frame.height - 2.0 {
            // Folding up: let SwiftUI animate the curtain fold-up smoothly inside the steady canvas, then trim canvas!
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, let panel = self.menuPanel, panel.isVisible else { return }
                let trimmedH = min(self.maxAllowedHeight, max(200, ceil(self.currentVisibleCardHeight + 26)))
                let trimmedFrame = NSRect(
                    x: panel.frame.origin.x,
                    y: self.anchoredTopY - trimmedH,
                    width: panel.frame.width,
                    height: trimmedH
                )
                panel.setFrame(trimmedFrame, display: false, animate: false)
            }
            deferredShrinkWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.34, execute: work)
        }
    }

    private var visibleCardScreenRect: NSRect {
        guard let panel = menuPanel else { return .zero }
        let cardH = currentVisibleCardHeight + 8
        return NSRect(
            x: panel.frame.minX + 14,
            y: panel.frame.maxY - cardH,
            width: 328,
            height: cardH
        )
    }

    private func closeMenuPanel() {
        removeDismissMonitors()
        statusItem.button?.highlight(false)
        menuPanel?.orderOut(nil)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        // Only dismiss when the user clicks OUTSIDE both the visible glass card AND the status bar button!
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, let panel = self.menuPanel, panel.isVisible else { return }
                let mouseLoc = NSEvent.mouseLocation
                if let btnWin = self.statusItem.button?.window, btnWin.frame.contains(mouseLoc) {
                    return
                }
                if !self.visibleCardScreenRect.contains(mouseLoc) {
                    self.closeMenuPanel()
                }
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self = self, let panel = self.menuPanel, panel.isVisible else { return event }
            if event.type == .keyDown && event.keyCode == 53 { // Escape key
                if self.escapeBackHandler?() == true {
                    return nil
                }
                self.closeMenuPanel()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if let evWin = event.window {
                    if evWin === panel {
                        // Even inside the transparent canvas below a folding card, clicking outside the visible glass card dismisses!
                        if !self.visibleCardScreenRect.contains(NSEvent.mouseLocation) {
                            self.closeMenuPanel()
                            return nil
                        }
                    } else if evWin !== self.statusItem.button?.window {
                        self.closeMenuPanel()
                    }
                }
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let gm = globalMouseMonitor {
            NSEvent.removeMonitor(gm)
            globalMouseMonitor = nil
        }
        if let lm = localKeyMonitor {
            NSEvent.removeMonitor(lm)
            localKeyMonitor = nil
        }
    }

    @objc func openDashboardWindow() {
        ensureDashboardWindow(initialWorkspace: .displayStudio)
    }

    @objc func openSystemSettingsWindow() {
        ensureDashboardWindow(initialWorkspace: .systemSettings)
        NotificationCenter.default.post(
            name: Notification.Name("HeliosSelectStudioWorkspace"),
            object: StudioWorkspaceItem.systemSettings.rawValue
        )
    }

    @objc private func toggleLaunchAtLoginFromMenu() {
        coordinator.setLaunchAtLogin(!coordinator.launchAtLogin)
    }

    private func ensureDashboardWindow(initialWorkspace: StudioWorkspaceItem) {
        if dashboardWindow == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1020, height: 700),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.title = "Helios Studio"
            win.minSize = NSSize(width: 900, height: 600)
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.isMovableByWindowBackground = true
            win.delegate = self
            win.center()
            win.isReleasedWhenClosed = false
            win.contentView = NSHostingView(rootView: HeliosDashboardWindowView(coordinator: coordinator, initialWorkspace: initialWorkspace))
            dashboardWindow = win
        }
        coordinator.refreshLaunchAtLoginStatus()
        NSApp.setActivationPolicy(.regular)
        dashboardWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quickDisconnectAllButMain() {
        try? coordinator.topology.disconnectAllButMain()
    }

    @objc private func quickConnectAll() {
        coordinator.topology.connectAllDisplays()
    }

    @objc private func quitApp() {
        coordinator.saveConfig()
        coordinator.audioManager.stopAllTaps()
        coordinator.streamManager.stopAllStreams()
        NSApp.terminate(nil)
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let urlStr = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: urlStr) else { return }
        let res = coordinator.commandRouter.executeURL(url)
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            if res.exitCode == 0,
               let okURLStr = comps.queryItems?.first(where: { $0.name == "x-success" })?.value,
               let okURL = URL(string: okURLStr) {
                NSWorkspace.shared.open(okURL)
            } else if res.exitCode != 0,
                      let errURLStr = comps.queryItems?.first(where: { $0.name == "x-error" })?.value,
                      let errURL = URL(string: errURLStr) {
                NSWorkspace.shared.open(errURL)
            }
        }
    }
}
