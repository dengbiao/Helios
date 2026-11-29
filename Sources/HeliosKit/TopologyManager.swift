import Foundation
import CoreGraphics
import ColorSync
import ApplicationServices
import CHeliosBridge

public enum TopologyError: LocalizedError, Equatable {
    case displayNotFound(String)
    case blackoutPrevented(String)
    case modeNotFound(String)
    case transactionFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .displayNotFound(let selector):
            return "未找到匹配的显示器: \(selector)"
        case .blackoutPrevented(let reason):
            return "防黑屏保护已拦截操作: \(reason)"
        case .modeNotFound(let desc):
            return "未找到目标显示模式: \(desc)"
        case .transactionFailed(let err):
            return "macOS WindowServer 显示事务执行失败 (CGError=\(err))"
        }
    }
}

/// Abstract backend protocol enabling both 100% deterministic unit tests and live macOS hardware control.
public protocol DisplayTopologyBackend: AnyObject {
    func fetchDisplays() -> [DisplayDevice]
    func updateSoftDisconnectedUUIDs(_ uuids: Set<String>)
    func setDisplayConnected(displayID: UInt32, uuid: String, connected: Bool) throws
    func setDisplayMode(displayID: UInt32, modeNumber: Int32) throws
    func setDisplayOrigin(displayID: UInt32, origin: CGPoint) throws
    func setMainDisplay(displayID: UInt32) throws
    func setMirror(sourceDisplayID: UInt32, masterDisplayID: UInt32?) throws
    func setRotation(displayID: UInt32, degrees: Int) throws
    func setHDREnabled(displayID: UInt32, enabled: Bool) throws
    func setUnderscan(displayID: UInt32, value: Double) throws
}

public extension DisplayTopologyBackend {
    func updateSoftDisconnectedUUIDs(_ uuids: Set<String>) {}
}

// MARK: - Live macOS WindowServer Backend

public final class LiveMacDisplayBackend: DisplayTopologyBackend {
    private var tagCounter: Int = 1
    private var assignedTagsByUUID: [String: Int] = [:]
    private var rememberedDevicesByUUID: [String: DisplayDevice] = [:]
    private var softDisconnectedUUIDs: Set<String> = []

    public init() {}

    public func updateSoftDisconnectedUUIDs(_ uuids: Set<String>) {
        softDisconnectedUUIDs = uuids
    }

    private func tagForUUID(_ uuid: String, isBuiltIn: Bool) -> Int {
        if let existing = assignedTagsByUUID[uuid] {
            return existing
        }
        let assigned: Int
        if isBuiltIn && !assignedTagsByUUID.values.contains(2) {
            assigned = 2
        } else {
            while assignedTagsByUUID.values.contains(tagCounter) || tagCounter == 2 {
                tagCounter += 1
            }
            assigned = tagCounter
            tagCounter += 1
        }
        assignedTagsByUUID[uuid] = assigned
        return assigned
    }

    public func fetchDisplays() -> [DisplayDevice] {
        var onlineIDs = [CGDirectDisplayID](repeating: 0, count: 32)
        var onlineCount: UInt32 = 0
        CGGetOnlineDisplayList(32, &onlineIDs, &onlineCount)
        let onlineSet = Set(onlineIDs.prefix(Int(onlineCount)))

        var allWSIDs = [CGDirectDisplayID](repeating: 0, count: 32)
        var allWSCount: UInt32 = 0
        ODGetAllWindowServerDisplays( &allWSIDs, 32, &allWSCount)

        var candidateIDs = Array(onlineSet)
        for id in allWSIDs.prefix(Int(allWSCount)) where id != 0 && !candidateIDs.contains(id) {
            candidateIDs.append(id)
        }
        // Built-in display on Apple Silicon almost always has displayID == 1 even when soft-disconnected
        // (note: CGDisplayCreateUUIDFromDisplayID(1) returns nil while disconnected, whereas CGDisplayIsBuiltin(1) == 1!)
        if !candidateIDs.contains(1) && CGDisplayIsBuiltin(1) == 1 {
            candidateIDs.append(1)
        }
        if let knownBuiltIn = rememberedDevicesByUUID.values.first(where: { $0.kind == .builtIn }),
           !candidateIDs.contains(knownBuiltIn.displayID),
           CGDisplayIsBuiltin(knownBuiltIn.displayID) == 1 {
            candidateIDs.append(knownBuiltIn.displayID)
        }
        candidateIDs.sort()

        var seenUUIDs = Set<String>()
        var result: [DisplayDevice] = []

        for id in candidateIDs {
            let isBuiltIn = CGDisplayIsBuiltin(id) == 1
            let isOnline = onlineSet.contains(id) && CGDisplayIsOnline(id) != 0
            let vendorNum = CGDisplayVendorNumber(id)
            let modelNum = CGDisplayModelNumber(id)
            let serialNum = CGDisplaySerialNumber(id)

            // Skip unused Apple Silicon hardware pipe placeholders (e.g. displayIDs 2, 3, 4 with vendor=0, model=0, offline)
            // before querying CoreGraphics UUID so SkyLight never logs spurious "Invalid display" errors.
            if !isBuiltIn && !isOnline && vendorNum == 0 && modelNum == 0 {
                continue
            }

            let infoDict = ODCopyCoreDisplayInfoDictionary(id)
            let namesDict = (infoDict?["DisplayProductName"] as? [String: String]) ?? [:]
            let rawLocalized = [namesDict["zh_CN"], namesDict["en_US"], namesDict.values.first]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }

            // Filter out macOS WindowServer's internal headless fallback dummy display ('unkn'/'virt'),
            // which WindowServer spawns when all physical displays are unplugged or soft-disabled.
            if DisplayDevice.isSystemHeadlessFallbackDisplay(
                isBuiltIn: isBuiltIn,
                vendorNumber: vendorNum,
                modelNumber: modelNum,
                serialNumber: serialNum,
                rawName: rawLocalized
            ) {
                continue
            }

            let uuid: String
            if let cfUUID = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
               let str = CFUUIDCreateString(nil, cfUUID) as String? {
                uuid = str
                // If we previously tracked an offline placeholder for built-in #1, migrate & remove placeholder
                if isBuiltIn, let oldPlaceholder = rememberedDevicesByUUID.removeValue(forKey: "BUILTIN-DISPLAY-1") {
                    assignedTagsByUUID[uuid] = oldPlaceholder.tagID
                }
            } else if isBuiltIn {
                // Reuse previously learned real UUID for built-in if available, otherwise stable placeholder
                if let knownBuiltIn = rememberedDevicesByUUID.values.first(where: { $0.kind == .builtIn }) {
                    uuid = knownBuiltIn.uuid
                } else {
                    uuid = "BUILTIN-DISPLAY-1"
                }
            } else {
                continue
            }
            guard !seenUUIDs.contains(uuid) else { continue }
            seenUUIDs.insert(uuid)

            let isActive = isOnline && (CGDisplayIsActive(id) != 0)
            let isMain = isOnline && (CGDisplayIsMain(id) != 0)
            let isMirrored = isOnline && (CGDisplayIsInMirrorSet(id) != 0)
            let mirrorMaster = isMirrored ? CGDisplayMirrorsDisplay(id) : 0

            let localizedName: String = {
                if isBuiltIn {
                    if let raw = rawLocalized, raw != "彩色LCD" && raw != "Color LCD" {
                        return raw
                    }
                    return "内建显示屏"
                }
                return rawLocalized ?? "External Display \(id)"
            }()
            let rawEN = namesDict["en_US"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let originalName = (rawEN?.isEmpty == false ? rawEN! : (isBuiltIn ? "Color LCD" : localizedName))

            let linkInfo = ODHardwareGetLinkInfo(id)
            let regPath: String = withUnsafePointer(to: linkInfo.registryPath) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: 512) { String(cString: $0) }
            }

            let mmSize = CGDisplayScreenSize(id)
            let bounds = isOnline ? CGDisplayBounds(id) : (rememberedDevicesByUUID[uuid]?.bounds ?? .zero)
            let rot = isOnline ? Int(CGDisplayRotation(id).rounded()) : (rememberedDevicesByUUID[uuid]?.rotation ?? 0)
            let supportsHDR = isOnline ? ODDisplaySupportsHDR(id) : false
            let hdrEnabled = isOnline ? ODDisplayIsHDREnabled(id) : false

            let modes = isOnline ? Self.enumerateModes(for: id, isBuiltIn: isBuiltIn) : (rememberedDevicesByUUID[uuid]?.availableModes ?? [])
            let curMode = isOnline ? Self.currentMode(for: id, from: modes) : rememberedDevicesByUUID[uuid]?.currentMode

            let kind: DisplayDeviceKind
            if isBuiltIn {
                kind = .builtIn
            } else if localizedName.localizedCaseInsensitiveContains("Sidecar") || localizedName.localizedCaseInsensitiveContains("iPad") {
                kind = .sidecar
            } else if localizedName.localizedCaseInsensitiveContains("Virtual") || CGDisplayVendorNumber(id) == 0x1E6D {
                kind = .virtualScreen
            } else {
                kind = .external
            }

            let maxNits = isBuiltIn ? 1600.0 : (supportsHDR ? 600.0 : 350.0)
            let tag = tagForUUID(uuid, isBuiltIn: isBuiltIn)

            let dev = DisplayDevice(
                tagID: tag,
                displayID: id,
                uuid: uuid,
                name: localizedName,
                originalName: originalName,
                productName: originalName,
                kind: kind,
                vendorNumber: vendorNum,
                modelNumber: modelNum,
                serialNumber: serialNum,
                sizeInMillimeters: mmSize,
                registryLocation: regPath,
                isConnected: isOnline,
                isOnline: isOnline,
                isActive: isActive,
                isMain: isMain,
                isMirrored: isMirrored,
                mirrorMasterDisplayID: mirrorMaster,
                bounds: bounds,
                rotation: rot,
                supportsHDR: supportsHDR,
                isHDREnabled: hdrEnabled,
                maxNominalNits: maxNits,
                minNominalNits: isBuiltIn ? 2.0 : 15.0,
                currentMode: curMode,
                availableModes: modes
            )
            rememberedDevicesByUUID[uuid] = dev
            result.append(dev)
        }

        // Include built-in display or explicitly soft-disconnected displays that vanished from CGSGetDisplayList,
        // while pruning physically unplugged external monitors and any stale headless fallback entries.
        for (uuid, cached) in Array(rememberedDevicesByUUID) where !seenUUIDs.contains(uuid) {
            if cached.isSystemHeadlessFallback {
                rememberedDevicesByUUID.removeValue(forKey: uuid)
                continue
            }
            guard cached.kind == .builtIn || softDisconnectedUUIDs.contains(uuid) else {
                rememberedDevicesByUUID.removeValue(forKey: uuid)
                continue
            }
            var offlineCopy = cached
            offlineCopy.isConnected = false
            offlineCopy.isOnline = false
            offlineCopy.isActive = false
            offlineCopy.isMain = false
            result.append(offlineCopy)
        }

        return result.sorted { $0.tagID < $1.tagID }
    }

    private static func enumerateModes(for displayID: UInt32, isBuiltIn: Bool) -> [DisplayModeItem] {
        let opts: [CFString: Any] = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any]
        guard let cfModes = CGDisplayCopyAllDisplayModes(displayID, opts as CFDictionary) as? [CGDisplayMode] else {
            return []
        }

        var nativeMaxRatio: Double = 0
        if isBuiltIn {
            for m in cfModes {
                let r = Double(m.width) / Double(max(1, m.height))
                if r > 0 {
                    nativeMaxRatio = nativeMaxRatio == 0 ? r : min(nativeMaxRatio, r)
                }
            }
        }

        var seen = Set<Int32>()
        var items: [DisplayModeItem] = []
        for m in cfModes {
            let modeNum = m.ioDisplayModeID
            guard !seen.contains(modeNum), m.isUsableForDesktopGUI() else { continue }
            seen.insert(modeNum)

            let w = m.width
            let h = m.height
            let pw = m.pixelWidth
            let ph = m.pixelHeight
            let isHiDPI = pw > w || ph > h
            let rate = m.refreshRate > 0 ? m.refreshRate : 60.0
            let isProMotion = ODIsDisplayModeProMotion(displayID, modeNum)
            let isVRR = ODIsDisplayModeVRR(displayID, modeNum)
            let minRate = ODGetDisplayModeMinRefreshRate(displayID, modeNum)
            let isNative = (m.ioFlags & UInt32(kDisplayModeNativeFlag)) != 0

            // Built-in Liquid Retina displays have ~16:10.4 taller ratio when notch ears are active vs exact 16:10 notchless
            let ratio = Double(w) / Double(max(1, h))
            let hasNotch = isBuiltIn && (ratio < 1.58)

            items.append(DisplayModeItem(
                modeNumber: modeNum,
                width: w,
                height: h,
                pixelWidth: pw,
                pixelHeight: ph,
                refreshRate: rate,
                minRefreshRate: minRate,
                isHiDPI: isHiDPI,
                isVRR: isVRR,
                isProMotion: isProMotion,
                isNative: isNative,
                hasNotchArea: hasNotch
            ))
        }

        return items.sorted { lhs, rhs in
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI && !rhs.isHiDPI }
            return lhs.refreshRate > rhs.refreshRate
        }
    }

    private static func currentMode(for displayID: UInt32, from modes: [DisplayModeItem]) -> DisplayModeItem? {
        guard let cur = CGDisplayCopyDisplayMode(displayID) else { return modes.first }
        let curNum = cur.ioDisplayModeID
        if let match = modes.first(where: { $0.modeNumber == curNum }) {
            return match
        }
        return DisplayModeItem(
            modeNumber: curNum,
            width: cur.width,
            height: cur.height,
            pixelWidth: cur.pixelWidth,
            pixelHeight: cur.pixelHeight,
            refreshRate: cur.refreshRate > 0 ? cur.refreshRate : 60.0,
            isHiDPI: cur.pixelWidth > cur.width
        )
    }

    public func setDisplayConnected(displayID: UInt32, uuid: String, connected: Bool) throws {
        var resolvedID = displayID
        if let cfUUID = CFUUIDCreateFromString(nil, uuid as CFString) {
            let lookedUp = CGDisplayGetDisplayIDFromUUID(cfUUID)
            if lookedUp != kCGNullDirectDisplay {
                resolvedID = lookedUp
            }
        }
        if resolvedID == kCGNullDirectDisplay {
            if let known = rememberedDevicesByUUID[uuid], known.kind == .builtIn, CGDisplayIsBuiltin(known.displayID) == 1 {
                resolvedID = known.displayID
            } else if CGDisplayIsBuiltin(1) == 1 {
                resolvedID = 1
            }
        }
        if connected && CGDisplayIsBuiltin(resolvedID) == 1 {
            _ = ODWakeLocalDisplayActivity()
        }

        var configRef: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&configRef)
        guard beginErr == .success, let config = configRef else {
            throw TopologyError.transactionFailed(beginErr.rawValue)
        }

        if !connected {
            // Detach any online displays currently mirroring resolvedID so they cleanly transition to standalone mode.
            var online = [CGDirectDisplayID](repeating: 0, count: 32)
            var count: UInt32 = 0
            CGGetOnlineDisplayList(32, &online, &count)
            for otherID in online.prefix(Int(count)) where otherID != resolvedID {
                if CGDisplayIsInMirrorSet(otherID) != 0 && CGDisplayMirrorsDisplay(otherID) == resolvedID {
                    CGConfigureDisplayMirrorOfDisplay(config, otherID, kCGNullDirectDisplay)
                }
            }
        } else if CGDisplayIsInMirrorSet(resolvedID) != 0 {
            let masterID = CGDisplayMirrorsDisplay(resolvedID)
            if masterID != kCGNullDirectDisplay {
                let masterOfflineOrDummy = (CGDisplayIsOnline(masterID) == 0) || DisplayDevice.isSystemHeadlessFallbackDisplay(
                    isBuiltIn: CGDisplayIsBuiltin(masterID) == 1,
                    vendorNumber: CGDisplayVendorNumber(masterID),
                    modelNumber: CGDisplayModelNumber(masterID),
                    serialNumber: CGDisplaySerialNumber(masterID),
                    rawName: nil
                )
                if masterOfflineOrDummy {
                    CGConfigureDisplayMirrorOfDisplay(config, resolvedID, kCGNullDirectDisplay)
                }
            }
        }

        let err = ODConfigureDisplayEnabled(config, resolvedID, connected)
        guard err == .success else {
            CGCancelDisplayConfiguration(config)
            throw TopologyError.transactionFailed(err.rawValue)
        }
        // Always use .forSession so macOS never bricks display persistence on disk!
        let commitErr = CGCompleteDisplayConfiguration(config, .forSession)
        guard commitErr == .success else {
            throw TopologyError.transactionFailed(commitErr.rawValue)
        }
    }

    public func setDisplayMode(displayID: UInt32, modeNumber: Int32) throws {
        var configRef: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&configRef)
        guard beginErr == .success, let config = configRef else {
            throw TopologyError.transactionFailed(beginErr.rawValue)
        }
        let err = ODConfigureDisplayModeNumber(config, displayID, modeNumber)
        guard err == .success else {
            CGCancelDisplayConfiguration(config)
            throw TopologyError.transactionFailed(err.rawValue)
        }
        let commitErr = CGCompleteDisplayConfiguration(config, .forSession)
        guard commitErr == .success else {
            throw TopologyError.transactionFailed(commitErr.rawValue)
        }
    }

    public func setDisplayOrigin(displayID: UInt32, origin: CGPoint) throws {
        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            throw TopologyError.transactionFailed(-1)
        }
        let err = CGConfigureDisplayOrigin(config, displayID, Int32(origin.x.rounded()), Int32(origin.y.rounded()))
        guard err == .success else {
            CGCancelDisplayConfiguration(config)
            throw TopologyError.transactionFailed(err.rawValue)
        }
        let commitErr = CGCompleteDisplayConfiguration(config, .forSession)
        guard commitErr == .success else {
            throw TopologyError.transactionFailed(commitErr.rawValue)
        }
    }

    public func setMainDisplay(displayID: UInt32) throws {
        // In CoreGraphics, designating a display at origin (0, 0) makes it the Main Display!
        let currentBounds = CGDisplayBounds(displayID)
        let dx = -currentBounds.origin.x
        let dy = -currentBounds.origin.y
        if abs(dx) < 0.5 && abs(dy) < 0.5 { return }

        var online = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &online, &count)

        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            throw TopologyError.transactionFailed(-1)
        }
        for id in online.prefix(Int(count)) {
            let b = CGDisplayBounds(id)
            let newX = (id == displayID) ? 0 : Int32((b.origin.x + dx).rounded())
            let newY = (id == displayID) ? 0 : Int32((b.origin.y + dy).rounded())
            CGConfigureDisplayOrigin(config, id, newX, newY)
        }
        let commitErr = CGCompleteDisplayConfiguration(config, .forSession)
        guard commitErr == .success else {
            throw TopologyError.transactionFailed(commitErr.rawValue)
        }
    }

    public func setMirror(sourceDisplayID: UInt32, masterDisplayID: UInt32?) throws {
        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            throw TopologyError.transactionFailed(-1)
        }
        let target = masterDisplayID ?? kCGNullDirectDisplay
        let err = CGConfigureDisplayMirrorOfDisplay(config, sourceDisplayID, target)
        guard err == .success else {
            CGCancelDisplayConfiguration(config)
            throw TopologyError.transactionFailed(err.rawValue)
        }
        let commitErr = CGCompleteDisplayConfiguration(config, .forSession)
        guard commitErr == .success else {
            throw TopologyError.transactionFailed(commitErr.rawValue)
        }
    }

    public func setRotation(displayID: UInt32, degrees: Int) throws {
        let normalized = ((degrees % 360) + 360) % 360
        let err = ODSetDisplayRotation(displayID, Int32(normalized))
        guard err == .success else {
            throw TopologyError.transactionFailed(err.rawValue)
        }
    }

    public func setHDREnabled(displayID: UInt32, enabled: Bool) throws {
        let err = ODDisplaySetHDREnabled(displayID, enabled)
        guard err == .success else {
            throw TopologyError.transactionFailed(err.rawValue)
        }
    }

    public func setUnderscan(displayID: UInt32, value: Double) throws {
        let clamped = Float(min(1.0, max(0.0, value)))
        let err = ODDisplaySetUnderscan(displayID, clamped)
        guard err == .success else {
            throw TopologyError.transactionFailed(err.rawValue)
        }
    }
}

// MARK: - DisplayTopologyManager (With BlackoutGuard & Hotplug Recovery)

public final class DisplayTopologyManager: ObservableObject {
    @Published public private(set) var displays: [DisplayDevice] = []
    @Published public var autoDisconnectBuiltInOnExternal: Bool = false
    /// Records whether the built-in display was closed while an external display was connected.
    @Published public private(set) var builtInClosedWithExternal: Bool = false
    /// Records whether the built-in display is currently open only because Helios auto-opened it when external display(s) disconnected.
    @Published public private(set) var builtInAutoOpened: Bool = false
    @Published public private(set) var favoriteModesByDisplaySlot: [String: Int32] = [:] // key: "\(uuid)#\(slot)"

    public let backend: DisplayTopologyBackend
    public var recoveryCooldownSeconds: TimeInterval = 0.75

    private var softDisconnectedUUIDs = Set<String>() {
        didSet {
            backend.updateSoftDisconnectedUUIDs(softDisconnectedUUIDs)
        }
    }
    private var manualBuiltInConnectOverride: Bool = false
    private var lastBuiltInRecoveryAttemptTime: CFAbsoluteTime = 0
    private var builtInRecoveryRetryCount: Int = 0
    private var pendingRecoveryRetryWork: DispatchWorkItem?

    private var lastBuiltInAutoCloseAttemptTime: CFAbsoluteTime = 0
    private var builtInAutoCloseRetryCount: Int = 0
    private var pendingAutoCloseRetryWork: DispatchWorkItem?
    private var isAutoAdjustingBuiltIn: Bool = false

    public var onTopologyChanged: (([DisplayDevice], [DisplayDevice]) -> Void)?
    public var onBuiltInAutoRecovered: ((DisplayDevice) -> Void)?
    public var onBuiltInMemoryStateChanged: (() -> Void)?

    public init(backend: DisplayTopologyBackend = LiveMacDisplayBackend(), deferInitialRefresh: Bool = false) {
        self.backend = backend
        if !deferInitialRefresh {
            refresh(forceReconcileBuiltIn: true)
        }
    }

    public func restoreBuiltInMemoryState(closedWithExternal: Bool, autoOpened: Bool) {
        self.builtInClosedWithExternal = closedWithExternal
        self.builtInAutoOpened = autoOpened
    }

    private func updateBuiltInMemoryState(closedWithExternal: Bool, autoOpened: Bool) {
        let changed = (builtInClosedWithExternal != closedWithExternal) || (builtInAutoOpened != autoOpened)
        builtInClosedWithExternal = closedWithExternal
        builtInAutoOpened = autoOpened
        if changed {
            onBuiltInMemoryStateChanged?()
        }
    }

    @discardableResult
    public func refresh(forceReconcileBuiltIn: Bool = false) -> [DisplayDevice] {
        let old = displays
        var fetched = backend.fetchDisplays().filter { !$0.isSystemHeadlessFallback }

        if isAutoAdjustingBuiltIn {
            displays = fetched
            if old != displays {
                onTopologyChanged?(old, displays)
            }
            return displays
        }

        let oldOnlineExternals = Set(old.filter { ($0.kind == .external || $0.kind == .sidecar) && $0.isOnline }.map(\.uuid))
        let newOnlineExternals = Set(fetched.filter { ($0.kind == .external || $0.kind == .sidecar) && $0.isOnline }.map(\.uuid))
        let externalJustConnected = !newOnlineExternals.subtracting(oldOnlineExternals).isEmpty
        let externalJustDisconnected = !oldOnlineExternals.subtracting(newOnlineExternals).isEmpty
        if externalJustConnected {
            manualBuiltInConnectOverride = false
        }

        let onlinePhysicalDisplays = fetched.filter { $0.isPhysicalDisplay && $0.isOnline }
        let hasOnlineExternal = fetched.contains { ($0.kind == .external || $0.kind == .sidecar) && $0.isOnline }

        if let builtIn = fetched.first(where: { $0.kind == .builtIn }) {
            if !builtIn.isOnline {
                // Built-in is currently CLOSED (soft-disconnected)
                if onlinePhysicalDisplays.isEmpty || (externalJustDisconnected && !hasOnlineExternal) {
                    // External display disconnected while built-in was closed -> Auto-open built-in & mark as autoOpened!
                    cancelBuiltInAutoCloseRetries()
                    updateBuiltInMemoryState(closedWithExternal: true, autoOpened: true)

                    let now = CFAbsoluteTimeGetCurrent()
                    if lastBuiltInRecoveryAttemptTime == 0 || (now - lastBuiltInRecoveryAttemptTime) >= recoveryCooldownSeconds {
                        lastBuiltInRecoveryAttemptTime = now
                        ConsoleLogger.shared.log(
                            .warning,
                            category: "BlackoutGuard",
                            "检测到外接显示器断开且内建显示屏此前处于关闭状态，正在自动打开内建显示屏 (\(builtIn.name)) 并记录自动打开标记！"
                        )
                        isAutoAdjustingBuiltIn = true
                        do {
                            try backend.setDisplayConnected(displayID: builtIn.displayID, uuid: builtIn.uuid, connected: true)
                            softDisconnectedUUIDs.remove(builtIn.uuid)
                        } catch {
                            ConsoleLogger.shared.log(
                                .error,
                                category: "BlackoutGuard",
                                "自动恢复内建显示屏首次事务失败，稍后将自动重试: \(error.localizedDescription)"
                            )
                        }
                        isAutoAdjustingBuiltIn = false

                        fetched = backend.fetchDisplays().filter { !$0.isSystemHeadlessFallback }
                        if let recoveredBuiltIn = fetched.first(where: { $0.kind == .builtIn && $0.isOnline }) {
                            cancelBuiltInRecoveryRetries()
                            if fetched.filter({ $0.isPhysicalDisplay && $0.isOnline }).count == 1 && !recoveredBuiltIn.isMain {
                                try? backend.setMainDisplay(displayID: recoveredBuiltIn.displayID)
                                fetched = backend.fetchDisplays().filter { !$0.isSystemHeadlessFallback }
                            }
                            let finalBuiltIn = fetched.first(where: { $0.kind == .builtIn }) ?? recoveredBuiltIn
                            onBuiltInAutoRecovered?(finalBuiltIn)
                        } else {
                            scheduleBuiltInRecoveryRetryIfNeeded()
                        }
                    } else {
                        scheduleBuiltInRecoveryRetryIfNeeded()
                    }
                } else if hasOnlineExternal {
                    // External is online and built-in is closed -> record that built-in is closed with external connected!
                    cancelBuiltInAutoCloseRetries()
                    updateBuiltInMemoryState(closedWithExternal: true, autoOpened: false)
                }
            } else {
                // Built-in is currently OPEN (online)
                let wasRecovering = (builtInRecoveryRetryCount > 0 || lastBuiltInRecoveryAttemptTime > 0)
                cancelBuiltInRecoveryRetries()

                if onlinePhysicalDisplays.count == 1 && !builtIn.isMain && fetched.contains(where: { $0.kind == .virtualScreen && $0.isOnline }) {
                    try? backend.setMainDisplay(displayID: builtIn.displayID)
                    fetched = backend.fetchDisplays().filter { !$0.isSystemHeadlessFallback }
                }
                if wasRecovering {
                    updateBuiltInMemoryState(closedWithExternal: true, autoOpened: true)
                    let latestBuiltIn = fetched.first(where: { $0.kind == .builtIn }) ?? builtIn
                    onBuiltInAutoRecovered?(latestBuiltIn)
                }

                if hasOnlineExternal {
                    let isRetryingAutoClose = (builtInAutoCloseRetryCount > 0 || lastBuiltInAutoCloseAttemptTime > 0)
                    let wantsAutoClose = builtInAutoOpened ||
                        (builtInClosedWithExternal && !manualBuiltInConnectOverride) ||
                        (autoDisconnectBuiltInOnExternal && !manualBuiltInConnectOverride)

                    if wantsAutoClose && (externalJustConnected || forceReconcileBuiltIn || isRetryingAutoClose) {
                        let now = CFAbsoluteTimeGetCurrent()
                        if lastBuiltInAutoCloseAttemptTime == 0 || (now - lastBuiltInAutoCloseAttemptTime) >= recoveryCooldownSeconds {
                            lastBuiltInAutoCloseAttemptTime = now
                            ConsoleLogger.shared.log(
                                .info,
                                category: "Topology",
                                "检测到外接显示器已连接，内建显示屏此前为\(builtInAutoOpened ? "自动打开" : "预设息屏")状态，正在自动恢复关闭内建显示屏 (\(builtIn.name))"
                            )
                            isAutoAdjustingBuiltIn = true
                            do {
                                try backend.setDisplayConnected(displayID: builtIn.displayID, uuid: builtIn.uuid, connected: false)
                                softDisconnectedUUIDs.insert(builtIn.uuid)
                            } catch {
                                ConsoleLogger.shared.log(
                                    .warning,
                                    category: "Topology",
                                    "外接重连自动关闭内建显示屏首次事务未完成，稍后将自动重试: \(error.localizedDescription)"
                                )
                            }
                            isAutoAdjustingBuiltIn = false

                            fetched = backend.fetchDisplays().filter { !$0.isSystemHeadlessFallback }
                            if let updatedBuiltIn = fetched.first(where: { $0.kind == .builtIn }), !updatedBuiltIn.isOnline {
                                cancelBuiltInAutoCloseRetries()
                                updateBuiltInMemoryState(closedWithExternal: true, autoOpened: false)
                            } else {
                                scheduleBuiltInAutoCloseRetryIfNeeded()
                            }
                        } else {
                            scheduleBuiltInAutoCloseRetryIfNeeded()
                        }
                    }
                } else {
                    // No external display is online while built-in is open:
                    // If built-in had previously been closed with an external display (e.g. unplugged during sleep),
                    // mark it as auto-opened so reconnecting the cable will close it again!
                    cancelBuiltInAutoCloseRetries()
                    if builtInClosedWithExternal && !builtInAutoOpened {
                        updateBuiltInMemoryState(closedWithExternal: true, autoOpened: true)
                    }
                }
            }
        }

        displays = fetched
        if old != displays {
            onTopologyChanged?(old, displays)
        }
        return displays
    }

    private func cancelBuiltInRecoveryRetries() {
        pendingRecoveryRetryWork?.cancel()
        pendingRecoveryRetryWork = nil
        builtInRecoveryRetryCount = 0
        lastBuiltInRecoveryAttemptTime = 0
    }

    private func cancelBuiltInAutoCloseRetries() {
        pendingAutoCloseRetryWork?.cancel()
        pendingAutoCloseRetryWork = nil
        builtInAutoCloseRetryCount = 0
        lastBuiltInAutoCloseAttemptTime = 0
    }

    private func scheduleBuiltInRecoveryRetryIfNeeded() {
        guard pendingRecoveryRetryWork == nil, builtInRecoveryRetryCount < 6 else { return }
        builtInRecoveryRetryCount += 1
        let delay = max(0.2, recoveryCooldownSeconds + 0.1)
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingRecoveryRetryWork = nil
            self.refresh()
        }
        pendingRecoveryRetryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func scheduleBuiltInAutoCloseRetryIfNeeded() {
        guard pendingAutoCloseRetryWork == nil, builtInAutoCloseRetryCount < 6 else { return }
        builtInAutoCloseRetryCount += 1
        let delay = max(0.2, recoveryCooldownSeconds + 0.1)
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingAutoCloseRetryWork = nil
            self.refresh(forceReconcileBuiltIn: true)
        }
        pendingAutoCloseRetryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Flexible Device Lookup (tagID, UUID, displayID, name, nameLike, main, builtin)

    public func resolveDisplay(
        tagID: Int? = nil,
        uuid: String? = nil,
        displayID: UInt32? = nil,
        name: String? = nil,
        nameLike: String? = nil,
        mainOnly: Bool = false,
        nonMainOnly: Bool = false
    ) -> DisplayDevice? {
        if let tagID = tagID {
            return displays.first { $0.tagID == tagID }
        }
        if let uuid = uuid, !uuid.isEmpty {
            return displays.first { $0.uuid.caseInsensitiveCompare(uuid) == .orderedSame }
        }
        if let displayID = displayID {
            return displays.first { $0.displayID == displayID }
        }
        if let name = name, !name.isEmpty {
            return displays.first {
                $0.name.caseInsensitiveCompare(name) == .orderedSame ||
                $0.originalName.caseInsensitiveCompare(name) == .orderedSame ||
                $0.productName.caseInsensitiveCompare(name) == .orderedSame
            }
        }
        if let nameLike = nameLike, !nameLike.isEmpty {
            if nameLike.caseInsensitiveCompare("builtin") == .orderedSame || nameLike.contains("内建") {
                if let b = displays.first(where: { $0.kind == .builtIn }) { return b }
            }
            return displays.first {
                $0.name.localizedCaseInsensitiveContains(nameLike) ||
                $0.originalName.localizedCaseInsensitiveContains(nameLike) ||
                $0.productName.localizedCaseInsensitiveContains(nameLike)
            }
        }
        if mainOnly {
            return displays.first { $0.isMain }
        }
        if nonMainOnly {
            return displays.first { $0.isOnline && !$0.isMain }
        }
        return displays.first { $0.isMain } ?? displays.first
    }

    public func resolveByGenericSelector(_ selector: String) -> DisplayDevice? {
        if let tag = Int(selector), let dev = resolveDisplay(tagID: tag) {
            return dev
        }
        if let did = UInt32(selector), let dev = resolveDisplay(displayID: did) {
            return dev
        }
        return resolveDisplay(uuid: selector) ?? resolveDisplay(name: selector) ?? resolveDisplay(nameLike: selector)
    }

    // MARK: Connection Management + BlackoutGuard

    public func canSafelyDisconnect(_ target: DisplayDevice) -> Bool {
        if target.kind == .virtualScreen {
            return true
        }
        let hasOtherOnlinePhysical = displays.contains { dev in
            dev.uuid != target.uuid && dev.isPhysicalDisplay && dev.isOnline
        }
        if hasOtherOnlinePhysical {
            return true
        }
        // Non-built-in displays (External / Sidecar) can always fall back to opening the MacBook built-in display!
        if target.kind != .builtIn, displays.contains(where: { $0.kind == .builtIn }) {
            return true
        }
        return false
    }

    public func setConnected(selector: String, connected: Bool) throws {
        guard let target = resolveByGenericSelector(selector) else {
            throw TopologyError.displayNotFound(selector)
        }

        let hasOnlineExternalBefore = displays.contains {
            $0.uuid != target.uuid && ($0.kind == .external || $0.kind == .sidecar) && $0.isOnline
        }

        if !connected {
            if target.kind != .virtualScreen {
                let hasOtherOnlinePhysical = displays.contains { dev in
                    dev.uuid != target.uuid && dev.isPhysicalDisplay && dev.isOnline
                }
                if !hasOtherOnlinePhysical {
                    if target.kind != .builtIn,
                       let offlineBuiltIn = displays.first(where: { $0.kind == .builtIn && !$0.isOnline }) {
                        ConsoleLogger.shared.log(
                            .info,
                            category: "BlackoutGuard",
                            "断开外接显示器「\(target.name)」时自动打开内建显示屏「\(offlineBuiltIn.name)」，并标记为自动打开状态"
                        )
                        isAutoAdjustingBuiltIn = true
                        do {
                            try backend.setDisplayConnected(
                                displayID: offlineBuiltIn.displayID,
                                uuid: offlineBuiltIn.uuid,
                                connected: true
                            )
                            softDisconnectedUUIDs.remove(offlineBuiltIn.uuid)
                            updateBuiltInMemoryState(closedWithExternal: true, autoOpened: true)
                            onBuiltInAutoRecovered?(offlineBuiltIn)
                        } catch {
                            isAutoAdjustingBuiltIn = false
                            throw error
                        }
                        isAutoAdjustingBuiltIn = false
                    } else {
                        throw TopologyError.blackoutPrevented("无法断开「\(target.name)」，因为它是当前唯一在线的物理屏幕。")
                    }
                }
            }
            softDisconnectedUUIDs.insert(target.uuid)
            if target.kind == .builtIn {
                manualBuiltInConnectOverride = false
                cancelBuiltInAutoCloseRetries()
                if hasOnlineExternalBefore {
                    updateBuiltInMemoryState(closedWithExternal: true, autoOpened: false)
                }
            }
        } else {
            softDisconnectedUUIDs.remove(target.uuid)
            if target.kind == .builtIn {
                cancelBuiltInAutoCloseRetries()
                if hasOnlineExternalBefore {
                    // User explicitly chose to open built-in display while external monitor is connected (Dual-Screen Mode)
                    manualBuiltInConnectOverride = true
                    updateBuiltInMemoryState(closedWithExternal: false, autoOpened: false)
                } else if builtInClosedWithExternal {
                    updateBuiltInMemoryState(closedWithExternal: true, autoOpened: true)
                }
            }
        }

        try backend.setDisplayConnected(displayID: target.displayID, uuid: target.uuid, connected: connected)
        ConsoleLogger.shared.log(.info, category: "Topology", "\(connected ? "已重连" : "已软断开")显示器: \(target.name) (UUID=\(target.uuid))")
        refresh()
    }

    /// Auto-opens the built-in display specifically as an external-disconnect fallback (preserving closedWithExternal=true, autoOpened=true).
    public func autoOpenBuiltInForExternalFallback() {
        guard let offlineBuiltIn = displays.first(where: { $0.kind == .builtIn && !$0.isOnline }) else { return }
        isAutoAdjustingBuiltIn = true
        try? backend.setDisplayConnected(displayID: offlineBuiltIn.displayID, uuid: offlineBuiltIn.uuid, connected: true)
        softDisconnectedUUIDs.remove(offlineBuiltIn.uuid)
        isAutoAdjustingBuiltIn = false
        updateBuiltInMemoryState(closedWithExternal: true, autoOpened: true)
        onBuiltInAutoRecovered?(offlineBuiltIn)
        refresh()
    }

    public func disconnectAllButMain() throws {
        guard let main = displays.first(where: { $0.isMain && $0.isOnline }) else {
            throw TopologyError.blackoutPrevented("当前未检测到在线主屏幕。")
        }
        for dev in displays where dev.uuid != main.uuid && dev.isOnline {
            try setConnected(selector: dev.uuid, connected: false)
        }
    }

    public func connectAllDisplays() {
        cancelBuiltInAutoCloseRetries()
        manualBuiltInConnectOverride = true
        isAutoAdjustingBuiltIn = true
        for dev in displays where !dev.isOnline {
            try? backend.setDisplayConnected(displayID: dev.displayID, uuid: dev.uuid, connected: true)
            softDisconnectedUUIDs.remove(dev.uuid)
        }
        isAutoAdjustingBuiltIn = false
        let updated = refresh()
        let hasOnlineExt = updated.contains { ($0.kind == .external || $0.kind == .sidecar) && $0.isOnline }
        let hasOnlineBuiltIn = updated.contains { $0.kind == .builtIn && $0.isOnline }
        if hasOnlineExt && hasOnlineBuiltIn {
            updateBuiltInMemoryState(closedWithExternal: false, autoOpened: false)
        }
    }

    // MARK: Resolution, HiDPI, Refresh Rate, Notch, Rotation, HDR & Favorites

    public func selectMode(
        for target: DisplayDevice,
        width: Int? = nil,
        height: Int? = nil,
        hiDPI: Bool? = nil,
        refreshRate: Double? = nil,
        notchEnabled: Bool? = nil
    ) throws {
        let cur = target.currentMode
        let wantW = width ?? cur?.width ?? Int(target.bounds.width)
        let wantH = height ?? cur?.height ?? Int(target.bounds.height)
        let wantHiDPI = hiDPI ?? cur?.isHiDPI ?? true
        let wantRate = refreshRate ?? cur?.refreshRate ?? 60.0

        var candidates = target.availableModes
        if let notch = notchEnabled, target.kind == .builtIn {
            let notchFiltered = candidates.filter { $0.hasNotchArea == notch }
            if !notchFiltered.isEmpty {
                candidates = notchFiltered
            }
        }

        let best = candidates.min { a, b in
            let distA = abs(a.width - wantW) * 10 + (height != nil ? abs(a.height - wantH) * 10 : 0)
                + (a.isHiDPI == wantHiDPI ? 0 : 5000)
                + Int(abs(a.refreshRate - wantRate) * 20)
            let distB = abs(b.width - wantW) * 10 + (height != nil ? abs(b.height - wantH) * 10 : 0)
                + (b.isHiDPI == wantHiDPI ? 0 : 5000)
                + Int(abs(b.refreshRate - wantRate) * 20)
            return distA < distB
        }

        guard let chosen = best else {
            throw TopologyError.modeNotFound("\(wantW)x\(wantH)")
        }
        try backend.setDisplayMode(displayID: target.displayID, modeNumber: chosen.modeNumber)
        ConsoleLogger.shared.log(.info, category: "Modes", "已切换「\(target.name)」模式至 \(chosen.formattedLabel)")
        refresh()
    }

    public func saveFavoriteMode(for target: DisplayDevice, slot: Int) {
        guard (1...5).contains(slot), let mode = target.currentMode else { return }
        favoriteModesByDisplaySlot["\(target.uuid)#\(slot)"] = mode.modeNumber
    }

    public func applyFavoriteMode(for target: DisplayDevice, slot: Int) throws {
        guard (1...5).contains(slot),
              let modeNum = favoriteModesByDisplaySlot["\(target.uuid)#\(slot)"] else {
            throw TopologyError.modeNotFound("Favorite slot \(slot) is empty")
        }
        try backend.setDisplayMode(displayID: target.displayID, modeNumber: modeNum)
        refresh()
    }

    public func setRotation(for target: DisplayDevice, degrees: Int, isOffset: Bool = false) throws {
        let base = isOffset ? target.rotation : 0
        let finalAngle = (((base + degrees) % 360) + 360) % 360
        try backend.setRotation(displayID: target.displayID, degrees: finalAngle)
        refresh()
    }

    public func setHDR(for target: DisplayDevice, enabled: Bool) throws {
        try backend.setHDREnabled(displayID: target.displayID, enabled: enabled)
        refresh()
    }

    public func setMain(for target: DisplayDevice) throws {
        try backend.setMainDisplay(displayID: target.displayID)
        refresh()
    }
}
