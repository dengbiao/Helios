import Foundation
import AppKit
import SwiftUI
import HeliosKit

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
    private static func saveHostingSnapshot<V: View>(_ view: V, width: CGFloat, fixedHeight: CGFloat? = nil, to path: String) {
        let wrapped = view.environment(\.colorScheme, .light)
        let hosting = NSHostingView(rootView: wrapped)
        let fitting = hosting.fittingSize
        let size = NSSize(width: width, height: fixedHeight ?? max(180, fitting.height))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
        }
    }

    @MainActor
    private static func renderAllPreviews(toDirectory dir: String) {
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let coord = HeliosCoordinator.shared
        coord.topology.refresh()

        let savedCompact = coord.menuCompactMode
        let savedCollapsed = coord.collapsedDisplayUUIDs

        coord.collapsedDisplayUUIDs.removeAll()
        coord.menuCompactMode = true
        saveHostingSnapshot(HeliosMenuBarPopoverView(coordinator: coord, onOpenDashboard: {}), width: 328, to: "\(dir)/compact_popover.png")

        coord.menuCompactMode = false
        saveHostingSnapshot(HeliosMenuBarPopoverView(coordinator: coord, onOpenDashboard: {}), width: 328, to: "\(dir)/expanded_popover.png")

        coord.menuCompactMode = savedCompact
        coord.collapsedDisplayUUIDs = savedCollapsed

        saveHostingSnapshot(HeliosDashboardWindowView(coordinator: coord), width: 920, fixedHeight: 640, to: "\(dir)/settings_window.png")
    }

    @MainActor
    private static func renderMenuPreviewPNG(to path: String) {
        _ = NSApplication.shared
        let coord = HeliosCoordinator.shared
        coord.topology.refresh()
        saveHostingSnapshot(HeliosMenuBarPopoverView(coordinator: coord, onOpenDashboard: {}), width: 328, to: path)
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
    private var maxAllowedHeight: CGFloat = 760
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
        setupStatusBarItem()
        setupFloatingMenuPanel()
        ConsoleLogger.shared.log(.info, category: "Lifecycle", "Helios 已启动 (HTTP API 端口: \(coordinator.httpPort))")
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
        let panelWidth: CGFloat = 328
        let panel = HeliosMenuBarFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 340),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let rootView = HeliosMenuBarPopoverView(
            coordinator: coordinator,
            onOpenDashboard: { [weak self] in
                self?.closeMenuPanel()
                self?.openDashboardWindow()
            },
            onPreferredHeightChange: { [weak self] newHeight in
                self?.resizeMenuPanelKeepingTopPinned(newHeight: newHeight, animated: true)
            },
            registerEscapeHandler: { [weak self] handler in
                self?.escapeBackHandler = handler
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(x: 0, y: 0, width: panelWidth, height: 340)
        panel.contentView = hosting

        self.menuPanel = panel
        self.menuHostingView = hosting
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            closeMenuPanel()
            let menu = NSMenu()
            menu.addItem(withTitle: "打开 Helios 设置面板...", action: #selector(openDashboardWindow), keyEquivalent: ",")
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

        let btnRectInWindow = button.convert(button.bounds, to: nil)
        let btnScreenRect = button.window?.convertToScreen(btnRectInWindow)
            ?? NSRect(x: (NSScreen.main?.frame.maxX ?? 1400) - 360, y: (NSScreen.main?.visibleFrame.maxY ?? 900), width: 28, height: 24)
        let screen = button.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)

        let panelWidth: CGFloat = 328
        self.anchoredTopY = btnScreenRect.minY - 6
        self.maxAllowedHeight = max(320, anchoredTopY - visFrame.minY - 16)

        hosting.layoutSubtreeIfNeeded()
        let fittedH = min(maxAllowedHeight, max(180, ceil(hosting.fittingSize.height)))
        let posX = min(visFrame.maxX - panelWidth - 8, max(visFrame.minX + 8, round(btnScreenRect.midX - panelWidth / 2)))
        let posY = anchoredTopY - fittedH

        panel.setFrame(NSRect(x: posX, y: posY, width: panelWidth, height: fittedH), display: true, animate: false)
        button.highlight(true)
        panel.makeKeyAndOrderFront(nil)
        installDismissMonitors()
    }

    private func resizeMenuPanelKeepingTopPinned(newHeight: CGFloat, animated: Bool) {
        guard let panel = menuPanel, panel.isVisible else { return }
        let targetH = min(maxAllowedHeight, max(180, ceil(newHeight)))
        guard abs(panel.frame.height - targetH) > 1.5 else { return }
        let newFrame = NSRect(
            x: panel.frame.origin.x,
            y: anchoredTopY - targetH,
            width: panel.frame.width,
            height: targetH
        )
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = animated ? 0.20 : 0.0
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(newFrame, display: true)
        }
    }

    private func closeMenuPanel() {
        removeDismissMonitors()
        statusItem.button?.highlight(false)
        menuPanel?.orderOut(nil)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        // Only dismiss when the user clicks OUTSIDE both the floating panel AND the status bar button!
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, let panel = self.menuPanel, panel.isVisible else { return }
                let mouseLoc = NSEvent.mouseLocation
                if let btnWin = self.statusItem.button?.window, btnWin.frame.contains(mouseLoc) {
                    return
                }
                if !panel.frame.contains(mouseLoc) {
                    self.closeMenuPanel()
                }
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self = self, let panel = self.menuPanel, panel.isVisible else { return event }
            if event.type == .keyDown && event.keyCode == 53 { // Escape key
                if self.escapeBackHandler?() == true {
                    return nil // Handled inline (stepped back from submenu to main menu!)
                }
                self.closeMenuPanel()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                // If user clicks on our own Settings window while menu panel is open, close menu panel cleanly
                if let evWin = event.window, evWin !== panel && evWin !== self.statusItem.button?.window {
                    self.closeMenuPanel()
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
        if dashboardWindow == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 920, height: 650),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.title = "Helios 设置"
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.isMovableByWindowBackground = true
            win.delegate = self
            win.center()
            win.isReleasedWhenClosed = false
            win.contentView = NSHostingView(rootView: HeliosDashboardWindowView(coordinator: coordinator))
            dashboardWindow = win
        }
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
