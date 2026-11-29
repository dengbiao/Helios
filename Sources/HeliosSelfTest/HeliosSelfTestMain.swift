import Foundation
import CoreGraphics
import HeliosKit
import CHeliosBridge

// MARK: - Lightweight Zero-Dependency Test Harness

final class TestHarness {
    struct Failure: Error {
        let message: String
    }

    private(set) var passedSuites = 0
    private(set) var failedSuites = 0
    private(set) var totalAssertions = 0
    private(set) var failureMessages: [String] = []

    func check(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #fileID, line: Int = #line) throws {
        totalAssertions += 1
        if !condition() {
            throw Failure(message: "[\(file):\(line)] \(message)")
        }
    }

    func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", file: String = #fileID, line: Int = #line) throws {
        totalAssertions += 1
        if actual != expected {
            throw Failure(message: "[\(file):\(line)] \(message) — expected (\(expected)), got (\(actual))")
        }
    }

    func checkNear(_ actual: Double, _ expected: Double, tolerance: Double = 0.01, _ message: String = "", file: String = #fileID, line: Int = #line) throws {
        totalAssertions += 1
        if abs(actual - expected) > tolerance {
            throw Failure(message: "[\(file):\(line)] \(message) — expected \(expected) ± \(tolerance), got \(actual)")
        }
    }

    func runSuite(_ name: String, block: (TestHarness) throws -> Void) {
        let start = CFAbsoluteTimeGetCurrent()
        do {
            try block(self)
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            passedSuites += 1
            print(String(format: "  [PASS] %-56s (%.1f ms)", (name as NSString).utf8String!, ms))
        } catch let f as Failure {
            failedSuites += 1
            let msg = "\(name): \(f.message)"
            failureMessages.append(msg)
            print("  [FAIL] \(msg)")
        } catch {
            failedSuites += 1
            let msg = "\(name): Unexpected error: \(error)"
            failureMessages.append(msg)
            print("  [FAIL] \(msg)")
        }
    }
}

// MARK: - Mock Backends for Deterministic Unit Testing

final class MockTopologyBackend: DisplayTopologyBackend {
    var simulatedDisplays: [DisplayDevice]
    var originsSet: [UInt32: CGPoint] = [:]
    var modesSet: [UInt32: Int32] = [:]
    var failNextConnectAttempts: Int = 0

    init(displays: [DisplayDevice]) {
        self.simulatedDisplays = displays
    }

    func fetchDisplays() -> [DisplayDevice] {
        simulatedDisplays
    }

    func setDisplayConnected(displayID: UInt32, uuid: String, connected: Bool) throws {
        if connected && failNextConnectAttempts > 0 {
            failNextConnectAttempts -= 1
            throw TopologyError.transactionFailed(1000)
        }
        guard let idx = simulatedDisplays.firstIndex(where: { $0.uuid == uuid }) else { return }
        simulatedDisplays[idx].isConnected = connected
        simulatedDisplays[idx].isOnline = connected
        simulatedDisplays[idx].isActive = connected
        if !connected && simulatedDisplays[idx].isMain {
            simulatedDisplays[idx].isMain = false
            if let nextOnline = simulatedDisplays.firstIndex(where: { $0.isOnline }) {
                simulatedDisplays[nextOnline].isMain = true
            }
        } else if connected && !simulatedDisplays.contains(where: { $0.isOnline && $0.isMain }) {
            simulatedDisplays[idx].isMain = true
        }
    }

    func setDisplayMode(displayID: UInt32, modeNumber: Int32) throws {
        modesSet[displayID] = modeNumber
        guard let idx = simulatedDisplays.firstIndex(where: { $0.displayID == displayID }),
              let mode = simulatedDisplays[idx].availableModes.first(where: { $0.modeNumber == modeNumber }) else { return }
        simulatedDisplays[idx].currentMode = mode
        simulatedDisplays[idx].bounds.size = CGSize(width: mode.width, height: mode.height)
    }

    func setDisplayOrigin(displayID: UInt32, origin: CGPoint) throws {
        originsSet[displayID] = origin
        guard let idx = simulatedDisplays.firstIndex(where: { $0.displayID == displayID }) else { return }
        simulatedDisplays[idx].bounds.origin = origin
    }

    func setMainDisplay(displayID: UInt32) throws {
        for i in simulatedDisplays.indices {
            simulatedDisplays[i].isMain = (simulatedDisplays[i].displayID == displayID)
        }
    }

    func setMirror(sourceDisplayID: UInt32, masterDisplayID: UInt32?) throws {
        guard let idx = simulatedDisplays.firstIndex(where: { $0.displayID == sourceDisplayID }) else { return }
        simulatedDisplays[idx].isMirrored = (masterDisplayID != nil)
        simulatedDisplays[idx].mirrorMasterDisplayID = masterDisplayID ?? 0
    }

    func setRotation(displayID: UInt32, degrees: Int) throws {
        guard let idx = simulatedDisplays.firstIndex(where: { $0.displayID == displayID }) else { return }
        simulatedDisplays[idx].rotation = degrees
    }

    func setHDREnabled(displayID: UInt32, enabled: Bool) throws {
        guard let idx = simulatedDisplays.firstIndex(where: { $0.displayID == displayID }) else { return }
        simulatedDisplays[idx].isHDREnabled = enabled
    }

    func setUnderscan(displayID: UInt32, value: Double) throws {}
}

final class MockDDCTransport: DDCTransport {
    var lastWrittenPayload: [UInt8] = []
    var lastAlternateFlag: Bool = false
    var simulatedReply: [UInt8]?

    func write(displayID: UInt32, payload: [UInt8], useAlternateAddress: Bool) -> Bool {
        lastWrittenPayload = payload
        lastAlternateFlag = useAlternateAddress
        return true
    }

    func read(displayID: UInt32, subAddress: UInt8, length: Int) -> [UInt8]? {
        simulatedReply
    }
}

final class MockDPCDTransport: DPCDTransport {
    var registers: [UInt32: UInt8] = [0x03000: 0x03, 0x03001: 0x01]
    var writeLog: [(UInt32, [UInt8])] = []

    func readDPCD(displayID: UInt32, address: UInt32, length: Int) -> [UInt8]? {
        (0..<UInt32(length)).map { registers[address + $0] ?? 0 }
    }

    func writeDPCD(displayID: UInt32, address: UInt32, data: [UInt8]) -> Bool {
        writeLog.append((address, data))
        for (i, b) in data.enumerated() {
            registers[address + UInt32(i)] = b
        }
        return true
    }
}

// MARK: - Self-Test Entry Point

@main
struct HeliosSelfTestMain {
    static func main() {
        print("========================================================================")
        print(" Helios Display Engine - Full Capability Self-Test & Hardware Verification")
        print("========================================================================")

        let h = TestHarness()

        // Suite 1: Topology, Soft-Disconnect & BlackoutGuard + Hotplug Auto-Recovery
        h.runSuite("1. Topology Soft-Disconnect & BlackoutGuard Safety") { t in
            let builtIn = DisplayDevice(
                tagID: 2, displayID: 1, uuid: "UUID-BUILTIN", name: "内建显示屏", originalName: "Color LCD",
                productName: "Color LCD", kind: .builtIn, vendorNumber: 1552, modelNumber: 41054, serialNumber: 1,
                sizeInMillimeters: CGSize(width: 302, height: 196), isMain: true,
                bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), maxNominalNits: 1600, minNominalNits: 2
            )
            let external = DisplayDevice(
                tagID: 3, displayID: 5, uuid: "UUID-MATEVIEW", name: "MateView", originalName: "MateView",
                productName: "MateView", kind: .external, vendorNumber: 8950, modelNumber: 28194, serialNumber: 99,
                sizeInMillimeters: CGSize(width: 600, height: 400), isMain: false,
                bounds: CGRect(x: 1512, y: 0, width: 1920, height: 1280), maxNominalNits: 500, minNominalNits: 15
            )
            let mock = MockTopologyBackend(displays: [builtIn, external])
            let mgr = DisplayTopologyManager(backend: mock)
            mgr.recoveryCooldownSeconds = 0
            var recoveryCallbackCount = 0
            mgr.onBuiltInAutoRecovered = { _ in recoveryCallbackCount += 1 }

            // 1a. Disconnecting built-in while external is active MUST succeed & record builtInClosedWithExternal=true, builtInAutoOpened=false
            try mgr.setConnected(selector: "UUID-BUILTIN", connected: false)
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-BUILTIN")?.isOnline, false, "Built-in should be soft-disconnected")
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-MATEVIEW")?.isMain, true, "MateView should become main display")
            try t.checkEqual(mgr.builtInClosedWithExternal, true, "Must record built-in was closed while external connected")
            try t.checkEqual(mgr.builtInAutoOpened, false, "Built-in is closed, not auto-opened")

            // 1b. Soft-disconnecting external MateView while built-in is offline MUST auto-enable built-in & record builtInAutoOpened=true!
            try mgr.setConnected(selector: "MateView", connected: false)
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-MATEVIEW")?.isOnline, false, "MateView should now be soft-disconnected")
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-BUILTIN")?.isOnline, true, "Built-in must auto-open when external is soft-disconnected")
            try t.checkEqual(mgr.builtInClosedWithExternal, true, "builtInClosedWithExternal remains true while auto-opened")
            try t.checkEqual(mgr.builtInAutoOpened, true, "builtInAutoOpened must be true after fallback auto-open")
            try t.check(recoveryCallbackCount >= 1, "onBuiltInAutoRecovered fired during external soft-disconnect fallback")

            // 1c. Disconnecting built-in now (when it is the sole online physical display) MUST be blocked by BlackoutGuard!
            var blockedBuiltIn = false
            do {
                try mgr.setConnected(selector: "UUID-BUILTIN", connected: false)
            } catch TopologyError.blackoutPrevented {
                blockedBuiltIn = true
            }
            try t.check(blockedBuiltIn, "BlackoutGuard must block disconnecting sole online built-in display!")

            // 1d. Desktop Mac (no built-in display): disconnecting sole external display MUST be blocked by BlackoutGuard!
            let desktopMock = MockTopologyBackend(displays: [external])
            let desktopMgr = DisplayTopologyManager(backend: desktopMock)
            var blockedDesktop = false
            do {
                try desktopMgr.setConnected(selector: "MateView", connected: false)
            } catch TopologyError.blackoutPrevented {
                blockedDesktop = true
            }
            try t.check(blockedDesktop, "BlackoutGuard must block disconnecting sole external display on desktop Mac!")

            // 1e. Reconnecting MateView MUST automatically close built-in again (since builtInAutoOpened == true)!
            //     Then physical unplug of MateView when WindowServer spawns 'unkn'/'virt' headless dummy MUST auto-open built-in again!
            try mgr.setConnected(selector: "MateView", connected: true)
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-MATEVIEW")?.isOnline, true, "MateView reconnected")
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-BUILTIN")?.isOnline, false, "Built-in MUST auto-close when external reconnects!")
            try t.checkEqual(mgr.builtInClosedWithExternal, true, "builtInClosedWithExternal stays true after auto-close")
            try t.checkEqual(mgr.builtInAutoOpened, false, "builtInAutoOpened resets to false once closed again")

            let headlessDummy = DisplayDevice(
                tagID: 99, displayID: 38, uuid: "E4B42F78-F4B4-4FBC-9784-A8D8BE71975D",
                name: "", originalName: "", productName: "", kind: .external,
                vendorNumber: 0x756E6B6E, modelNumber: 0x76697274, serialNumber: 0,
                isConnected: true, isOnline: true, isActive: true, isMain: true,
                bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)
            )
            try t.checkEqual(headlessDummy.isSystemHeadlessFallback, true, "Must identify WindowServer 'unkn'/'virt' dummy")
            mock.simulatedDisplays[1].isOnline = false
            mock.simulatedDisplays[1].isActive = false
            mock.simulatedDisplays[1].isMain = false
            mock.simulatedDisplays.append(headlessDummy)
            let prevRecoveries = recoveryCallbackCount
            mgr.refresh()
            try t.check(!mgr.displays.contains(where: { $0.displayID == 38 }), "Headless dummy display 38 must be filtered out")
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-BUILTIN")?.isOnline, true, "Built-in must auto-reconnect despite WindowServer dummy display!")
            try t.checkEqual(mgr.builtInAutoOpened, true, "Hot-unplug auto-open sets builtInAutoOpened=true")
            try t.checkEqual(recoveryCallbackCount, prevRecoveries + 1, "onBuiltInAutoRecovered fired on hot-unplug")
            mock.simulatedDisplays.removeAll { $0.displayID == 38 }

            // 1f. Physical cable re-plug -> Built-in auto-closes! Then unplug with software CGVirtualDisplay -> Built-in auto-opens & becomes Main!
            let virtualDisp = DisplayDevice(
                tagID: 4, displayID: 40, uuid: "UUID-VIRTUAL", name: "Helios 4K Virtual", originalName: "Helios 4K Virtual",
                productName: "Helios 4K Virtual", kind: .virtualScreen, vendorNumber: 0x1E6D, modelNumber: 0x9001, serialNumber: 12345,
                isOnline: true, isActive: true, isMain: true, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)
            )
            mock.simulatedDisplays[1].isOnline = true
            mock.simulatedDisplays[1].isActive = true
            mock.simulatedDisplays.append(virtualDisp)
            mgr.refresh()
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-BUILTIN")?.isOnline, false, "Physical cable re-plug must auto-close built-in display!")
            try t.checkEqual(mgr.builtInAutoOpened, false, "builtInAutoOpened cleared after physical re-plug auto-close")

            mock.simulatedDisplays[1].isOnline = false
            mock.simulatedDisplays[1].isActive = false
            mgr.refresh()
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-BUILTIN")?.isOnline, true, "Built-in must auto-reconnect even if CGVirtualDisplay is online")
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-BUILTIN")?.isMain, true, "Built-in must be promoted to Main over headless CGVirtualDisplay")
            try t.checkEqual(mgr.builtInAutoOpened, true, "builtInAutoOpened=true after unplugging external")
            mock.simulatedDisplays.removeAll { $0.uuid == "UUID-VIRTUAL" }

            // 1g. Dual-Screen manual override + Hardware Mirror Mode:
            //     Plug external back in (built-in auto-closes), then user explicitly turns built-in ON -> future unplug/replug keeps built-in ON!
            mock.simulatedDisplays[1].isOnline = true
            mock.simulatedDisplays[1].isActive = true
            mgr.refresh()
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-BUILTIN")?.isOnline, false, "Auto-closed on re-plug")

            try mgr.setConnected(selector: "UUID-BUILTIN", connected: true)
            try t.checkEqual(mgr.builtInClosedWithExternal, false, "Manual open with external connected clears builtInClosedWithExternal")
            try t.checkEqual(mgr.builtInAutoOpened, false, "Manual open clears builtInAutoOpened")

            // Unplug & re-plug in Dual-Screen mode -> built-in MUST stay ON!
            mock.simulatedDisplays[1].isOnline = false
            mock.simulatedDisplays[1].isActive = false
            mgr.refresh()
            try t.checkEqual(mgr.builtInAutoOpened, false, "Built-in was already manually open, so not marked autoOpened")
            mock.simulatedDisplays[1].isOnline = true
            mock.simulatedDisplays[1].isActive = true
            mgr.refresh()
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-BUILTIN")?.isOnline, true, "Built-in stays ON in Dual-Screen mode when external reconnects")

            // Verify Hardware Mirror Mode (built-in online with isActive=false, isMirrored=true): both displays can safely disconnect
            mock.simulatedDisplays[0].isOnline = true
            mock.simulatedDisplays[0].isActive = false
            mock.simulatedDisplays[0].isMirrored = true
            mock.simulatedDisplays[0].mirrorMasterDisplayID = 5
            mock.simulatedDisplays[1].isOnline = true
            mock.simulatedDisplays[1].isActive = true
            mock.simulatedDisplays[1].isMirrored = true
            mgr.refresh()
            try t.checkEqual(mgr.canSafelyDisconnect(mgr.resolveDisplay(uuid: "UUID-MATEVIEW")!), true, "Can disconnect mirror master when built-in mirror peer is online")
            try t.checkEqual(mgr.canSafelyDisconnect(mgr.resolveDisplay(uuid: "UUID-BUILTIN")!), true, "Can disconnect mirror peer when external master is online")

            // 1h. Transient WindowServer transaction failure on first hotplug recovery attempt -> succeeds on retry refresh
            mock.simulatedDisplays[0].isMirrored = false
            mock.simulatedDisplays[0].mirrorMasterDisplayID = 0
            mock.simulatedDisplays[1].isMirrored = false
            mgr.refresh()
            try mgr.setConnected(selector: "UUID-BUILTIN", connected: false)
            mock.failNextConnectAttempts = 1
            mock.simulatedDisplays[1].isOnline = false
            mock.simulatedDisplays[1].isActive = false
            mgr.refresh()
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-BUILTIN")?.isOnline, false, "First attempt simulated transient WindowServer lock")
            mgr.refresh()
            try t.checkEqual(mgr.resolveDisplay(uuid: "UUID-BUILTIN")?.isOnline, true, "Second refresh retry must bring built-in back online")

            // 1i. Persistence across HeliosCoordinator restarts (config.json saves builtInClosedWithExternal & builtInAutoOpened)
            let persistCfgURL = FileManager.default.temporaryDirectory.appendingPathComponent("helios-builtin-mem-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: persistCfgURL) }
            let persistMock1 = MockTopologyBackend(displays: [builtIn, external])
            let coord1 = HeliosCoordinator(topologyBackend: persistMock1, configURL: persistCfgURL)
            try coord1.topology.setConnected(selector: "UUID-BUILTIN", connected: false)
            persistMock1.simulatedDisplays[1].isOnline = false
            persistMock1.simulatedDisplays[1].isActive = false
            coord1.topology.refresh()
            try t.checkEqual(coord1.topology.builtInClosedWithExternal, true)
            try t.checkEqual(coord1.topology.builtInAutoOpened, true)

            // Simulate app relaunch after user plugged MateView back in -> coord2 must load persisted state & auto-close built-in!
            let persistMock2 = MockTopologyBackend(displays: [builtIn, external])
            let coord2 = HeliosCoordinator(topologyBackend: persistMock2, configURL: persistCfgURL)
            try t.checkEqual(coord2.topology.resolveDisplay(uuid: "UUID-BUILTIN")?.isOnline, false, "Relaunched coordinator auto-closed built-in from persisted state")
            try t.checkEqual(coord2.topology.builtInClosedWithExternal, true)
            try t.checkEqual(coord2.topology.builtInAutoOpened, false)
            let cliState = coord2.commandRouter.execute(arguments: ["get", "-builtInState"]).output
            try t.check(cliState.contains("\"builtInClosedWithExternal\":true") && cliState.contains("\"builtInOnline\":false"), "CLI -builtInState reflects persisted state")
        }

        // Suite 2: Adaptive Layout Anchors (All 16 Directions) & Configuration Protection
        h.runSuite("2. Adaptive Layout Anchors & Config Protection") { t in
            let mainRect = CGRect(x: 0, y: 0, width: 1920, height: 1280)
            let sideSize = CGSize(width: 1512, height: 982)

            let topCentered = AdaptiveLayoutEngine.computeAnchoredOrigin(movingSize: sideSize, targetBounds: mainRect, direction: .top)
            try t.checkNear(Double(topCentered.x), (1920.0 - 1512.0) / 2.0, "Top center X")
            try t.checkNear(Double(topCentered.y), -982.0, "Top center Y")

            let rightBottom = AdaptiveLayoutEngine.computeAnchoredOrigin(movingSize: sideSize, targetBounds: mainRect, direction: .rightBottom)
            try t.checkNear(Double(rightBottom.x), 1920.0, "RightBottom X")
            try t.checkNear(Double(rightBottom.y), 1280.0 - 982.0, "RightBottom Y")

            // Verify protection enforcement restores dropped refresh rate & re-anchors origin on resolution change
            let m120 = DisplayModeItem(modeNumber: 10, width: 1920, height: 1280, pixelWidth: 3840, pixelHeight: 2560, refreshRate: 120.0, isHiDPI: true)
            let m60 = DisplayModeItem(modeNumber: 11, width: 1920, height: 1280, pixelWidth: 3840, pixelHeight: 2560, refreshRate: 60.0, isHiDPI: true)
            let d1 = DisplayDevice(
                tagID: 1, displayID: 5, uuid: "D1", name: "Primary", originalName: "Primary", productName: "Primary",
                kind: .external, vendorNumber: 10, modelNumber: 20, serialNumber: 1,
                isMain: true, bounds: mainRect, currentMode: m120, availableModes: [m120, m60]
            )
            let d2 = DisplayDevice(
                tagID: 2, displayID: 6, uuid: "D2", name: "Secondary", originalName: "Secondary", productName: "Secondary",
                kind: .external, vendorNumber: 10, modelNumber: 20, serialNumber: 2,
                isMain: false, bounds: CGRect(x: 3000, y: 500, width: 1512, height: 982)
            )
            let mock = MockTopologyBackend(displays: [d1, d2])
            let topo = DisplayTopologyManager(backend: mock)
            let layout = AdaptiveLayoutEngine()
            layout.setProtectionAll(for: d1, enabled: true)
            try layout.moveDisplay(d2, relativeTo: d1, direction: .left, topology: topo)

            // Simulate macOS wake bug: refresh rate drops to 60Hz & D2 drifts
            mock.simulatedDisplays[0].currentMode = m60
            mock.simulatedDisplays[1].bounds.origin = CGPoint(x: -2000, y: -500)
            topo.refresh()

            layout.enforceProtections(topology: topo)
            try t.checkEqual(topo.resolveDisplay(uuid: "D1")?.currentMode?.refreshRate, 120.0, "Protection must restore 120Hz")
            try t.checkNear(Double(topo.resolveDisplay(uuid: "D2")?.bounds.origin.x ?? 0), -1512.0, "Anchor must restore left X")

            // Test swapIdenticalDisplays
            let beforeD1Origin = topo.resolveDisplay(uuid: "D1")!.bounds.origin
            let beforeD2Origin = topo.resolveDisplay(uuid: "D2")!.bounds.origin
            try layout.swapIdenticalDisplays(topology: topo)
            try t.checkEqual(topo.resolveDisplay(uuid: "D1")?.bounds.origin, beforeD2Origin, "Swap D1->D2")
            try t.checkEqual(topo.resolveDisplay(uuid: "D2")?.bounds.origin, beforeD1Origin, "Swap D2->D1")

            // Verify Menu Panel Screen-Clamping never overflows above menu bar even with stale off-screen anchor!
            let screenFull = CGRect(x: 0, y: 0, width: 1680, height: 1120)
            let screenVisible = CGRect(x: 0, y: 0, width: 1680, height: 1095) // 25pt menu bar at top
            let staleDriftedButtonRect = CGRect(x: 3100, y: 1450, width: 28, height: 24)
            let clamped = AdaptiveLayoutEngine.computeClampedMenuPanelFrame(
                desiredSize: CGSize(width: 324, height: 760),
                buttonScreenRect: staleDriftedButtonRect,
                screenFrame: screenFull,
                screenVisibleFrame: screenVisible
            )
            try t.check(clamped.maxY <= screenVisible.maxY - 5.0, "Menu top edge must never exceed visibleFrame.maxY (below menu bar)")
            try t.check(clamped.minY >= screenVisible.minY + 8.0, "Menu bottom edge must stay inside visibleFrame")
            try t.check(screenVisible.contains(clamped), "Clamped menu frame must be 100% inside visible screen bounds")
        }

        // Suite 3: Display Groups (Nits Normalization & Automatic PPI UI Scale Matching)
        h.runSuite("3. Display Groups Nits Sync & PPI Scale Matching") { t in
            // 50% slider on 1600-nit XDR (~350 nits) mapped onto a 350-nit external SDR monitor should yield ~100% on SDR!
            let mapped = DisplayGroupEngine.mapNormalizedBrightnessViaNits(
                sourceSlider: 0.5,
                sourceMinNits: 2.0,
                sourceMaxNits: 1600.0,
                targetMinNits: 15.0,
                targetMaxNits: 350.0
            )
            try t.check(mapped.hardwareBrightness > 0.95, "350 nits on 350-nit monitor should map near 1.0")

            // Very low brightness (4 nits) mapped onto a monitor with 20-nit minimum backlight should trigger software dimming!
            let dimMapped = DisplayGroupEngine.mapNormalizedBrightnessViaNits(
                sourceSlider: 0.08,
                sourceMinNits: 2.0,
                sourceMaxNits: 500.0,
                targetMinNits: 20.0,
                targetMaxNits: 350.0
            )
            try t.checkEqual(dimMapped.hardwareBrightness, 0.0, "Sub-minimum nits sets hardware backlight to 0")
            try t.check(dimMapped.softwareScale < 1.0 && dimMapped.softwareScale > 0.0, "Software dimming factor engaged")

            // PPI UI Scale Matching: 14" MacBook (1512px / 11.9in ≈ 127 PPI) -> 27" 4K monitor (23.5in wide -> 3008px mode ≈ 128 PPI!)
            let macbook = DisplayDevice(
                tagID: 2, displayID: 1, uuid: "MBP", name: "MBP", originalName: "MBP", productName: "MBP",
                kind: .builtIn, vendorNumber: 1, modelNumber: 1, serialNumber: 1,
                sizeInMillimeters: CGSize(width: 302, height: 196),
                bounds: CGRect(x: 0, y: 0, width: 1512, height: 982)
            )
            let modes27 = [
                DisplayModeItem(modeNumber: 1, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60, isHiDPI: true),
                DisplayModeItem(modeNumber: 2, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60, isHiDPI: true),
                DisplayModeItem(modeNumber: 3, width: 3008, height: 1692, pixelWidth: 6016, pixelHeight: 3384, refreshRate: 60, isHiDPI: true)
            ]
            let ext27 = DisplayDevice(
                tagID: 3, displayID: 2, uuid: "EXT27", name: "27-inch", originalName: "27-inch", productName: "27-inch",
                kind: .external, vendorNumber: 2, modelNumber: 2, serialNumber: 2,
                sizeInMillimeters: CGSize(width: 597, height: 336),
                bounds: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
                availableModes: modes27
            )
            let matched = DisplayGroupEngine.bestMatchingUIScaleMode(reference: macbook, target: ext27)
            try t.checkEqual(matched?.width, 3008, "3008x1692 on 27-inch matches MacBook ~127 logical PPI")
        }

        // Suite 4: DDC/CI VCP Framing, Checksum & MCCS Capabilities Parser
        h.runSuite("4. DDC/CI Checksum, Reply Parser & Capabilities Grammar") { t in
            let mockDDC = MockDDCTransport()
            let ctrl = DDCCIController(transport: mockDDC)

            // Set luminance (0x10) to 75 (0x004B) -> [0x84, 0x03, 0x10, 0x00, 0x4B, chk]
            _ = ctrl.setVCP(displayID: 5, vcp: DDCVCPCode.luminance.rawValue, value: 75)
            let expectedChk: UInt8 = 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 0x4B
            try t.checkEqual(mockDDC.lastWrittenPayload, [0x84, 0x03, 0x10, 0x00, 0x4B, expectedChk], "DDC Set VCP frame + XOR checksum")

            // Simulate valid 11-byte VCP reply: cur=80 (0x50), max=100 (0x64) for VCP 0x10
            var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x50]
            var replyXor: UInt8 = 0x50
            for b in reply { replyXor ^= b }
            reply.append(replyXor)
            mockDDC.simulatedReply = reply

            let readBack = ctrl.getVCP(displayID: 5, vcp: 0x10)
            try t.checkEqual(readBack?.currentValue, 80, "Parsed DDC current value")
            try t.checkEqual(readBack?.maxValue, 100, "Parsed DDC max value")

            // Parse nested MCCS capabilities string
            let capStr = "(prot(monitor)type(lcd)model(HUAWEI MateView)cmds(01 02 03 07 E3 F3)vcp(02 04 10 12 60(0F 11 1B) 62 8D D6(01 04)))"
            let parsedCap = DDCCIController.parseCapabilitiesString(capStr)
            try t.checkEqual(parsedCap.modelName, "HUAWEI MateView")
            try t.check(parsedCap.supportedVCPCodes.contains(0x10) && parsedCap.supportedVCPCodes.contains(0x60), "VCP codes extracted")
            try t.checkEqual(parsedCap.discreteValuesByVCP[0x60], [0x0F, 0x11, 0x1B], "Discrete input select codes extracted")
        }

        // Suite 5: DP-AUX HDMI-CEC Tunneling & Smart TV Network Protocols + Wake-on-LAN
        h.runSuite("5. DPCD HDMI-CEC Tunneling, Smart TV LAN & Wake-on-LAN") { t in
            let mockDPCD = MockDPCDTransport()
            let cec = DPCDCECController(transport: mockDPCD)

            let parsedInput = CECCommandAction.parse("input:2.1.0.0")
            try t.checkEqual(parsedInput, .activeSource(physicalAddressHi: 0x21, physicalAddressLo: 0x00))

            let ok = cec.sendCEC(displayID: 5, action: .volumeUp(steps: 1), destination: .audioSystem)
            try t.check(ok, "CEC send over DPCD succeeded")
            // Playback1 (4) -> AudioSystem (5) => header 0x45, opcode 0x44, operand 0x41
            try t.check(mockDPCD.writeLog.contains(where: { $0.0 == 0x03010 && $0.1 == [0x45, 0x44, 0x41] }), "DPCD 0x03010 CEC VolumeUp frame")

            // Wake-on-LAN 102-byte magic packet
            let wol = NetworkDeviceController.buildWakeOnLANPacket(macAddress: "AA:BB:CC:11:22:33")
            try t.checkEqual(wol?.count, 102, "WoL packet must be 102 bytes")

            // LG webOS & Yamaha YXC payload builders
            let lgCfg = NetworkDeviceConfig(name: "LG C4", brand: .lgWebOS, host: "192.168.1.50")
            let lgSpec = NetworkDeviceController.buildNetworkCommandPayload(device: lgCfg, command: "setVolume", intValue: 35)
            try t.check(lgSpec.endpointURL == "ws://192.168.1.50:3000" && (lgSpec.body?.contains("ssap:\\/\\/audio\\/setVolume") == true || lgSpec.body?.contains("ssap://audio/setVolume") == true), "LG SSAP payload")

            let yamahaCfg = NetworkDeviceConfig(name: "Yamaha", brand: .yamahaAVR, host: "192.168.1.60")
            let ySpec = NetworkDeviceController.buildNetworkCommandPayload(device: yamahaCfg, command: "switchInput", stringValue: "hdmi2")
            try t.checkEqual(ySpec.endpointURL, "http://192.168.1.60/YamahaExtendedControl/v1/main/setInput?input=hdmi2")
        }

        // Suite 6: Driverless CoreAudio DSP (Gain, Mute, 3-Band Biquad EQ & Soft-Limiter)
        h.runSuite("6. Driverless Audio Tap Availability & Real-Time Stereo DSP") { t in
            try t.check(ODDriverlessAudioProcessor.isTapAPIAvailable(), "macOS CATapDescription API must be present")
            let proc = ODDriverlessAudioProcessor(targetDeviceUID: "test-device-uid")!

            // Test unity gain -> 0.5x attenuation -> soft limiter on >1.5x boost -> mute zeroing
            var samples: [Float] = [0.5, -0.5, 0.8, -0.8, 0.25, -0.25, 0.9, -0.9]
            proc.volume = 0.5
            samples.withUnsafeMutableBufferPointer { ptr in
                proc.processInterleavedStereoFloatBuffer(ptr.baseAddress!, frameCount: 4, sampleRate: 48000)
            }
            try t.checkNear(Double(samples[0]), 0.25, tolerance: 0.001, "0.5x volume attenuation L")
            try t.checkNear(Double(samples[1]), -0.25, tolerance: 0.001, "0.5x volume attenuation R")

            // Test 3-Band EQ + Boost Soft-Limiter (never exceeds [-1.0, +1.0])
            var loudSamples = [Float](repeating: 0.95, count: 64)
            proc.volume = 1.8
            proc.bassGainDB = 6.0
            proc.trebleGainDB = 4.0
            loudSamples.withUnsafeMutableBufferPointer { ptr in
                proc.processInterleavedStereoFloatBuffer(ptr.baseAddress!, frameCount: 32, sampleRate: 48000)
            }
            try t.check(loudSamples.allSatisfy { abs($0) <= 1.0001 }, "Soft limiter prevents digital clipping above 0 dBFS")

            // Test mute
            proc.muted = true
            loudSamples.withUnsafeMutableBufferPointer { ptr in
                proc.processInterleavedStereoFloatBuffer(ptr.baseAddress!, frameCount: 32, sampleRate: 48000)
            }
            try t.check(loudSamples.allSatisfy { $0 == 0.0 }, "Mute zeroes output buffer")
        }

        // Suite 7: .cube 3D LUT Parser, ColorSync Binary ICC v2.4 Verification & CIFilter Chain
        h.runSuite("7. 3D .cube LUT, ColorSync ICC Profile Verify & CIFilters") { t in
            let sampleCube = """
            TITLE "Warm Cinema 2x2x2"
            DOMAIN_MIN 0.0 0.0 0.0
            DOMAIN_MAX 1.0 1.0 1.0
            LUT_3D_SIZE 2
            0.0 0.0 0.0
            1.0 0.0 0.0
            0.0 0.9 0.0
            1.0 0.9 0.0
            0.0 0.0 0.8
            1.0 0.0 0.8
            0.0 0.9 0.8
            1.0 0.9 0.8
            """
            let parsedLUT = try CubeLUT.parse(cubeText: sampleCube)
            try t.checkEqual(parsedLUT.title, "Warm Cinema 2x2x2")
            let midEval = parsedLUT.evaluate(r: 0.5, g: 0.5, b: 0.5)
            try t.checkNear(Double(midEval.x), 0.5, tolerance: 0.01)
            try t.checkNear(Double(midEval.y), 0.45, tolerance: 0.01)
            try t.checkNear(Double(midEval.z), 0.40, tolerance: 0.01)

            // Build a 17x17x17 Retouched LUT ICC Profile and validate via Apple's ColorSyncProfileVerify!
            let retouchedLUT = CubeLUT.makeRetouchedLUT(
                saturation: 1.15,
                hueRadians: 0.05,
                contrast: 1.08,
                gamma: 2.2,
                temperatureKelvin: 5800
            )
            let iccData = ICCProfileEngine.buildICCProfileData(description: "Helios SelfTest 3D LUT Profile", lut: retouchedLUT)
            let verification = ICCProfileEngine.verifyICCProfileData(iccData)
            try t.check(verification.isValid, "ColorSyncProfileVerify must accept generated ICC profile (notes: \(verification.warningsOrErrors))")

            // Verify Gamma Transfer Table math & CIFilter chain construction
            var softState = SoftwareColorState()
            softState.softwareBrightness = 0.4
            let tables = ColorAndFilterManager.computeTransferTables(for: softState)
            try t.checkEqual(tables.r.count, 256)
            try t.checkNear(Double(tables.r[255]), 0.4, tolerance: 0.01, "Peak white scaled to 40% software brightness")

            let filters = ColorAndFilterManager.buildCIFilterChain(
                parameters: ["sharpenLuminance": 0.6, "gaussianBlur": 1.5, "sepia": 0.3],
                customLUT: retouchedLUT
            )
            try t.checkEqual(filters.count, 4, "3D LUT + 3 CoreImage filters instantiated")
        }

        // Suite 8: Binary EDID 1.4/CTA-861, VESA DSC 1.2a PPS & Override Plist Decoders
        h.runSuite("8. Binary EDID, DSC 1.2a PPS & Override Plist Generators") { t in
            // Construct valid 128-byte EDID for "HWP" (Huawei/HP) MateView 60cm x 40cm
            var edid = [UInt8](repeating: 0, count: 128)
            edid[1...6] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
            // 'H'=8, 'W'=23, 'P'=16 -> (8<<10)|(23<<5)|16 = 0x22F0
            edid[8] = 0x22; edid[9] = 0xF0
            edid[10] = 0x22; edid[11] = 0x6E
            edid[16] = 33; edid[17] = 33 // Week 33, 2023
            edid[18] = 1; edid[19] = 4   // EDID 1.4
            edid[21] = 60; edid[22] = 40 // 60cm x 40cm
            // Descriptor block 1 at 54: Monitor name (0xFC) = "MateView\n"
            edid[54] = 0; edid[55] = 0; edid[56] = 0; edid[57] = 0xFC; edid[58] = 0
            let nameBytes = Array("MateView\n    ".utf8)
            for i in 0..<min(13, nameBytes.count) { edid[59 + i] = nameBytes[i] }
            var sum: UInt8 = 0
            for i in 0..<127 { sum = sum &+ edid[i] }
            edid[127] = 0 &- sum

            let decodedEDID = DisplayDiagnosticsEngine.decodeEDID(Data(edid))
            try t.checkEqual(decodedEDID?.manufacturerCode, "HWP")
            try t.checkEqual(decodedEDID?.manufactureYear, 2023)
            try t.checkEqual(decodedEDID?.monitorName, "MateView")
            try t.checkEqual(decodedEDID?.checksumValid, true)

            // Construct VESA DSC 1.2a PPS header: DSC 1.2, 10 bpc, 12.00 bpp (192/16 = 0x00C0), 3840x2560
            var pps = [UInt8](repeating: 0, count: 128)
            pps[0] = 0x12 // v1.2
            pps[3] = (10 << 4) | 11 // 10 bpc
            pps[4] = 0x30 // block_pred + convert_rgb + bpp_hi=0
            pps[5] = 192  // 192 / 16 = 12.0 bpp
            pps[6] = 0x0A; pps[7] = 0x00 // 2560 height
            pps[8] = 0x0F; pps[9] = 0x00 // 3840 width
            pps[10] = 0x00; pps[11] = 0x80 // 128 slice height
            pps[12] = 0x07; pps[13] = 0x80 // 1920 slice width

            let dsc = DisplayDiagnosticsEngine.decodeDSCPPS(pps)
            try t.checkEqual(dsc?.dscVersionMajor, 1)
            try t.checkEqual(dsc?.dscVersionMinor, 2)
            try t.checkEqual(dsc?.bitsPerComponent, 10)
            try t.checkNear(dsc?.bitsPerPixel ?? 0, 12.0, tolerance: 0.001)
            try t.checkEqual(dsc?.picWidth, 3840)
            try t.checkEqual(dsc?.picHeight, 2560)

            let plistData = try VirtualScreenManager.generateDisplayOverridePlistData(
                vendorID: 8950,
                productID: 28194,
                productName: "MateView",
                scaledResolutions: [(2560, 1706), (1920, 1280)]
            )
            try t.check(plistData.count > 100, "Override XML plist generated")
        }

        // Suite 9: Live Hardware Enumeration, Offline Built-in Detection & Diagnostics on M5 Pro
        h.runSuite("9. Live M5 Pro Hardware Topology & Diagnostics Verification") { t in
            let tempConfig = FileManager.default.temporaryDirectory.appendingPathComponent("helios-selftest-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: tempConfig) }

            let liveCoord = HeliosCoordinator(configURL: tempConfig)
            let displays = liveCoord.topology.refresh()
            try t.check(!displays.isEmpty, "Live Mac must report at least 1 display")

            let onlineDisplays = displays.filter(\.isOnline)
            try t.check(!onlineDisplays.isEmpty, "At least 1 display must be actively online")
            try t.check(!displays.contains(where: \.isSystemHeadlessFallback), "No system headless fallback dummy display in topology")

            // If only 1 display is currently online, verify BlackoutGuard blocks built-in / desktop sole display while allowing external -> built-in fallback
            if onlineDisplays.count == 1, let sole = onlineDisplays.first {
                if sole.kind == .builtIn || !displays.contains(where: { $0.kind == .builtIn }) {
                    try t.checkEqual(liveCoord.topology.canSafelyDisconnect(sole), false, "Live BlackoutGuard protects sole physical display (\(sole.name))")
                } else {
                    try t.checkEqual(liveCoord.topology.canSafelyDisconnect(sole), true, "External display can fall back to built-in display (\(sole.name))")
                }
            }

            if let mainDisp = onlineDisplays.first(where: \.isMain) ?? onlineDisplays.first {
                let edidReport = liveCoord.diagnostics.generateEDIDReport(for: mainDisp)
                let dpcdReport = liveCoord.diagnostics.generateDPCDReport(for: mainDisp)
                try t.check(edidReport.contains("EDID"), "Live EDID report generated for \(mainDisp.name)")
                try t.check(dpcdReport.contains("Bits Per Component"), "Live DPCD/Framebuffer report generated for \(mainDisp.name)")
            }
        }

        // Suite 10: Live CGVirtualDisplay Creation, Online WindowServer Registration & Clean Teardown
        h.runSuite("10. Live CGVirtualDisplay Creation & Clean Teardown E2E") { t in
            let vm = VirtualScreenManager()
            try t.check(vm.isSupported, "CGVirtualDisplay must be supported on macOS")

            let testDef = VirtualScreenDefinition(
                name: "Helios SelfTest Virtual",
                aspectWidth: 16,
                aspectHeight: 9,
                diagonalInches: 24.0,
                hiDPI: true,
                refreshRate: 60.0,
                useCustomResolutionList: true,
                customResolutions: ["1920x1080"]
            )
            let created = try vm.createVirtualScreen(testDef, connectImmediately: true)
            defer {
                vm.discardAll()
            }

            guard let vdID = vm.activeDisplayIDsByDefID[created.id] else {
                throw TestHarness.Failure(message: "Virtual screen did not produce a valid CGDirectDisplayID")
            }
            try t.check(vdID != kCGNullDirectDisplay, "Virtual CGDirectDisplayID must be non-zero (\(vdID))")

            // Wait briefly for WindowServer registration and confirm display is recognized
            usleep(250_000)
            var online = [CGDirectDisplayID](repeating: 0, count: 32)
            var count: UInt32 = 0
            CGGetOnlineDisplayList(32, &online, &count)
            try t.check(online.prefix(Int(count)).contains(vdID), "WindowServer must list new CGVirtualDisplay (\(vdID)) as online!")

            // Cleanly discard and confirm removal
            vm.discardVirtualScreen(id: created.id)
            usleep(200_000)
            CGGetOnlineDisplayList(32, &online, &count)
            try t.check(!online.prefix(Int(count)).contains(vdID), "Discarded CGVirtualDisplay must disappear cleanly from WindowServer")
        }

        // Suite 11: Live HTTP Server + CLI Command Router + URL Scheme + Token Auth Round-Trip
        h.runSuite("11. Live HTTP Server, CLI Router & URL Scheme E2E") { t in
            let tempConfig = FileManager.default.temporaryDirectory.appendingPathComponent("helios-http-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: tempConfig) }

            let coord = HeliosCoordinator(configURL: tempConfig)
            let testPort: UInt16 = UInt16.random(in: 56100...56900)
            coord.startHTTPServer(port: testPort)
            defer { coord.httpServer?.stop() }
            usleep(150_000)

            // 1. Query identifiers via real localhost HTTP GET
            let url = URL(string: "http://127.0.0.1:\(testPort)/command/get?identifiers")!
            let sem = DispatchSemaphore(value: 0)
            var status = 0
            var body = ""
            URLSession.shared.dataTask(with: url) { data, resp, _ in
                status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                body = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 3.0)

            try t.checkEqual(status, 200, "HTTP /command/get?identifiers returned 200 OK")
            try t.check(body.contains("\"uuid\""), "HTTP JSON body contains live display UUIDs")

            // 2. Verify URL scheme router (`helios://get?keyboardReport`)
            let urlRes = coord.commandRouter.executeURL(URL(string: "helios://get?keyboardReport")!)
            try t.checkEqual(urlRes.exitCode, 0)
            try t.check(urlRes.output.contains("Helios Keyboard & OSD Integration Report"), "URL scheme routed keyboardReport")

            // 3. Verify API token protection blocks unauthenticated calls
            coord.apiToken = "secret123"
            let denied = coord.commandRouter.execute(arguments: ["get", "-identifiers"])
            try t.checkEqual(denied.exitCode, 401, "Missing token rejected with 401")
            let allowed = coord.commandRouter.execute(arguments: ["get", "-identifiers", "-token=secret123"])
            try t.checkEqual(allowed.exitCode, 0, "Valid token accepted")

            // 4. Verify Per-Display Lifecycle Event Hook & Apple Logo Ambience Curve
            coord.apiToken = nil
            var hookTriggered = false
            let markerFile = FileManager.default.temporaryDirectory.appendingPathComponent("helios-hook-\(UUID().uuidString).txt")
            defer { try? FileManager.default.removeItem(at: markerFile) }
            coord.eventHooks = [
                EventHookRule(event: .onWake, shellCommand: "echo WOKEN > '\(markerFile.path)'", enabled: true)
            ]
            coord.fireLifecycleHooks(event: .onWake, display: nil)
            for _ in 0..<20 {
                if FileManager.default.fileExists(atPath: markerFile.path) {
                    hookTriggered = true
                    break
                }
                usleep(50_000)
            }
            try t.check(hookTriggered, "Per-display lifecycle shell hook executed on wake event")

            let ambLevel = BrightnessAndAppleEngine.computeAmbienceLogoLevel(averageLuma: 0.8, previousLevel: 0.2)
            try t.check(ambLevel > 0.2 && ambLevel <= 1.0, "PROLED Apple Logo Ambience curve smoothed properly")
        }

        // Suite 12: LaunchAtLogin Manager, LaunchAgent Plist Integrity, CLI & Config Backward Compatibility
        h.runSuite("12. LaunchAtLogin Manager, Plist Integrity & CLI E2E") { t in
            let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("helios-loginitem-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempRoot) }

            let tempAgentsDir = tempRoot.appendingPathComponent("LaunchAgents", isDirectory: true)
            let tempConfig = tempRoot.appendingPathComponent("config.json")

            // 1. Verify legacy config.json without "launchAtLogin" decodes cleanly without dropping user settings
            let legacyJSON = #"{"httpPort": 55888, "showNitsInMenu": false, "menuCompactMode": true}"#.data(using: .utf8)!
            try legacyJSON.write(to: tempConfig)

            let loginMgr = LaunchAtLoginManager(
                customLaunchAgentsDir: tempAgentsDir,
                allowSMAppService: false,
                customExecutablePath: "/Applications/Helios.app/Contents/MacOS/Helios"
            )
            let coord = HeliosCoordinator(configURL: tempConfig, launchAtLoginManager: loginMgr)
            try t.checkEqual(coord.httpPort, 55888, "Legacy config httpPort preserved")
            try t.checkEqual(coord.menuCompactMode, true, "Legacy config menuCompactMode preserved")
            try t.checkEqual(coord.launchAtLogin, false, "Starts disabled in isolated LaunchAgents directory")

            // 2. Enable via CLI command router and validate generated LaunchAgent XML plist
            let onRes = coord.commandRouter.execute(arguments: ["set", "-launchAtLogin=on"])
            try t.checkEqual(onRes.exitCode, 0)
            try t.checkEqual(coord.launchAtLogin, true, "Coordinator launchAtLogin updated to true")
            try t.checkEqual(coord.commandRouter.execute(arguments: ["get", "-launchAtLogin"]).output, "on")
            try t.check(FileManager.default.fileExists(atPath: loginMgr.launchAgentPlistURL.path), "LaunchAgent plist written")

            let plistData = try Data(contentsOf: loginMgr.launchAgentPlistURL)
            let plistObj = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any]
            try t.checkEqual(plistObj?["Label"] as? String, "com.helios.displayengine")
            try t.checkEqual(plistObj?["RunAtLoad"] as? Bool, true)
            try t.checkEqual(plistObj?["LimitLoadToSessionType"] as? String, "Aqua")
            try t.checkEqual(plistObj?["ProgramArguments"] as? [String], ["/Applications/Helios.app/Contents/MacOS/Helios"])

            // 3. Toggle off via CLI and confirm plist removal & persisted config update
            let toggleRes = coord.commandRouter.execute(arguments: ["toggle", "-launchAtLogin"])
            try t.checkEqual(toggleRes.exitCode, 0)
            try t.checkEqual(coord.launchAtLogin, false, "Toggled off cleanly")
            try t.checkEqual(coord.commandRouter.execute(arguments: ["get", "-launchAtLogin"]).output, "off")
            try t.check(!FileManager.default.fileExists(atPath: loginMgr.launchAgentPlistURL.path), "LaunchAgent plist removed on disable")
        }

        print("------------------------------------------------------------------------")
        print(" Summary: \(h.passedSuites) suites passed, \(h.failedSuites) failed (\(h.totalAssertions) assertions verified)")
        print("========================================================================")

        if h.failedSuites > 0 {
            Foundation.exit(1)
        }
    }
}
