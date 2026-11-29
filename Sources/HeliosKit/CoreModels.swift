import Foundation
import CoreGraphics

// MARK: - Console Logging

public enum LogLevel: String, Codable, CaseIterable, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
}

public struct ConsoleLogEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let level: LogLevel
    public let category: String
    public let message: String

    public init(id: UUID = UUID(), timestamp: Date = Date(), level: LogLevel, category: String, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
    }
}

public final class ConsoleLogger: ObservableObject {
    public static let shared = ConsoleLogger()

    @Published public private(set) var entries: [ConsoleLogEntry] = []
    private let lock = NSLock()
    public var maxEntries: Int = 500
    public var echoToStdout: Bool = false

    public init() {}

    public func log(_ level: LogLevel, category: String, _ message: String) {
        let entry = ConsoleLogEntry(level: level, category: category, message: message)
        if echoToStdout {
            print("[\(entry.level.rawValue)][\(category)] \(message)")
        }
        lock.lock()
        var snapshot = entries
        snapshot.append(entry)
        if snapshot.count > maxEntries {
            snapshot.removeFirst(snapshot.count - maxEntries)
        }
        lock.unlock()

        if Thread.isMainThread {
            self.entries = snapshot
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.entries = snapshot
            }
        }
    }

    public func clear() {
        lock.lock()
        lock.unlock()
        if Thread.isMainThread {
            entries.removeAll()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.entries.removeAll()
            }
        }
    }
}

// MARK: - Display & Mode Models

public enum DisplayDeviceKind: String, Codable, Equatable, Sendable {
    case builtIn = "BuiltIn"
    case external = "External"
    case virtualScreen = "VirtualScreen"
    case sidecar = "Sidecar"
}

public struct DisplayModeItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { "\(modeNumber)-\(width)x\(height)-\(pixelWidth)x\(pixelHeight)-\(Int(refreshRate * 100))" }
    public let modeNumber: Int32
    public let width: Int
    public let height: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let minRefreshRate: Double
    public let isHiDPI: Bool
    public let isVRR: Bool
    public let isProMotion: Bool
    public let isNative: Bool
    public let hasNotchArea: Bool

    public var aspectRatioText: String {
        guard height > 0 else { return "16:9" }
        let g = Self.gcd(width, height)
        return "\(width / g):\(height / g)"
    }

    public var formattedLabel: String {
        let hidpiTag = isHiDPI ? "HiDPI" : "LoDPI"
        let rateTag: String
        if isProMotion {
            rateTag = "ProMotion"
        } else if isVRR && minRefreshRate > 0 {
            rateTag = "\(Int(minRefreshRate))-\(Int(refreshRate.rounded()))Hz VRR"
        } else {
            rateTag = String(format: refreshRate.truncatingRemainder(dividingBy: 1) == 0 ? "%.0fHz" : "%.2fHz", refreshRate)
        }
        return "\(width) × \(height) (\(hidpiTag) · \(rateTag))"
    }

    public init(
        modeNumber: Int32,
        width: Int,
        height: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        refreshRate: Double,
        minRefreshRate: Double = 0,
        isHiDPI: Bool,
        isVRR: Bool = false,
        isProMotion: Bool = false,
        isNative: Bool = false,
        hasNotchArea: Bool = false
    ) {
        self.modeNumber = modeNumber
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
        self.minRefreshRate = minRefreshRate
        self.isHiDPI = isHiDPI
        self.isVRR = isVRR
        self.isProMotion = isProMotion
        self.isNative = isNative
        self.hasNotchArea = hasNotchArea
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int {
        var x = abs(a), y = abs(b)
        while y != 0 {
            let t = x % y
            x = y
            y = t
        }
        return max(1, x)
    }
}

public struct DisplayDevice: Identifiable, Codable, Equatable, Sendable {
    public var id: String { uuid }
    public let tagID: Int
    public let displayID: UInt32
    public let uuid: String
    public var name: String
    public let originalName: String
    public let productName: String
    public let kind: DisplayDeviceKind
    public let vendorNumber: UInt32
    public let modelNumber: UInt32
    public let serialNumber: UInt32
    public let alphanumericSerial: String
    public let yearOfManufacture: Int
    public let weekOfManufacture: Int
    public let sizeInMillimeters: CGSize
    public let registryLocation: String

    public var isConnected: Bool
    public var isOnline: Bool
    public var isActive: Bool
    public var isMain: Bool
    public var isMirrored: Bool
    public var mirrorMasterDisplayID: UInt32
    public var bounds: CGRect
    public var rotation: Int
    public var supportsHDR: Bool
    public var isHDREnabled: Bool
    public var maxNominalNits: Double
    public var minNominalNits: Double
    public var currentMode: DisplayModeItem?
    public var availableModes: [DisplayModeItem]

    public var diagonalInches: Double {
        guard sizeInMillimeters.width > 0, sizeInMillimeters.height > 0 else { return 0 }
        let diagMM = hypot(sizeInMillimeters.width, sizeInMillimeters.height)
        return diagMM / 25.4
    }

    public var logicalPPI: Double {
        guard sizeInMillimeters.width > 0, bounds.width > 0 else { return 110.0 }
        let widthInches = sizeInMillimeters.width / 25.4
        return Double(bounds.width) / widthInches
    }

    /// True when this device represents a real physical display panel (BuiltIn, External monitor, or Sidecar iPad),
    /// excluding headless software CGVirtualDisplay screens and macOS WindowServer internal fallback framebuffers.
    public var isPhysicalDisplay: Bool {
        guard !isSystemHeadlessFallback else { return false }
        switch kind {
        case .builtIn, .external, .sidecar:
            return true
        case .virtualScreen:
            return false
        }
    }

    /// Detects macOS SkyLight / WindowServer's internal headless fallback dummy display
    /// (vendor 'unkn' = 0x756E6B6E / 1970170734, model 'virt' = 0x76697274 / 1986622068),
    /// which WindowServer creates automatically whenever all physical displays are unplugged or soft-disabled.
    public var isSystemHeadlessFallback: Bool {
        Self.isSystemHeadlessFallbackDisplay(
            isBuiltIn: kind == .builtIn,
            vendorNumber: vendorNumber,
            modelNumber: modelNumber,
            serialNumber: serialNumber,
            rawName: originalName.isEmpty ? name : originalName
        )
    }

    public static func isSystemHeadlessFallbackDisplay(
        isBuiltIn: Bool,
        vendorNumber: UInt32,
        modelNumber: UInt32,
        serialNumber: UInt32,
        rawName: String?
    ) -> Bool {
        guard !isBuiltIn else { return false }
        // 'unkn' (0x756E6B6E = 1970170734) + 'virt' (0x76697274 = 1986622068)
        if vendorNumber == 0x756E6B6E && modelNumber == 0x76697274 {
            return true
        }
        let trimmed = (rawName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if vendorNumber == 0x756E6B6E && serialNumber == 0 && trimmed.isEmpty {
            return true
        }
        return false
    }

    public init(
        tagID: Int,
        displayID: UInt32,
        uuid: String,
        name: String,
        originalName: String,
        productName: String,
        kind: DisplayDeviceKind,
        vendorNumber: UInt32,
        modelNumber: UInt32,
        serialNumber: UInt32,
        alphanumericSerial: String = "",
        yearOfManufacture: Int = 0,
        weekOfManufacture: Int = 0,
        sizeInMillimeters: CGSize = .zero,
        registryLocation: String = "",
        isConnected: Bool = true,
        isOnline: Bool = true,
        isActive: Bool = true,
        isMain: Bool = false,
        isMirrored: Bool = false,
        mirrorMasterDisplayID: UInt32 = 0,
        bounds: CGRect = .zero,
        rotation: Int = 0,
        supportsHDR: Bool = false,
        isHDREnabled: Bool = false,
        maxNominalNits: Double = 350.0,
        minNominalNits: Double = 5.0,
        currentMode: DisplayModeItem? = nil,
        availableModes: [DisplayModeItem] = []
    ) {
        self.tagID = tagID
        self.displayID = displayID
        self.uuid = uuid
        self.name = name
        self.originalName = originalName
        self.productName = productName
        self.kind = kind
        self.vendorNumber = vendorNumber
        self.modelNumber = modelNumber
        self.serialNumber = serialNumber
        self.alphanumericSerial = alphanumericSerial
        self.yearOfManufacture = yearOfManufacture
        self.weekOfManufacture = weekOfManufacture
        self.sizeInMillimeters = sizeInMillimeters
        self.registryLocation = registryLocation
        self.isConnected = isConnected
        self.isOnline = isOnline
        self.isActive = isActive
        self.isMain = isMain
        self.isMirrored = isMirrored
        self.mirrorMasterDisplayID = mirrorMasterDisplayID
        self.bounds = bounds
        self.rotation = rotation
        self.supportsHDR = supportsHDR
        self.isHDREnabled = isHDREnabled
        self.maxNominalNits = maxNominalNits
        self.minNominalNits = minNominalNits
        self.currentMode = currentMode
        self.availableModes = availableModes
    }
}

// MARK: - Adaptive Layout & Protection Models

public enum AdaptiveAnchorDirection: String, Codable, CaseIterable, Sendable {
    case topLeftCorner
    case topLeft
    case top
    case topRight
    case topRightCorner
    case leftTop
    case left
    case leftBottom
    case rightTop
    case right
    case rightBottom
    case bottomLeftCorner
    case bottomLeft
    case bottom
    case bottomRight
    case bottomRightCorner
}

public struct LayoutProtectionRule: Codable, Equatable, Sendable {
    public var displayUUID: String
    public var protectResolution: Bool = false
    public var lockedWidth: Int?
    public var lockedHeight: Int?
    public var lockedHiDPI: Bool?

    public var protectRefreshRate: Bool = false
    public var lockedRefreshRate: Double?

    public var protectHDR: Bool = false
    public var lockedHDR: Bool?

    public var protectRotation: Bool = false
    public var lockedRotation: Int?

    public var protectAsMain: Bool = false
    public var protectSDRProfileURL: String?
    public var protectHDRProfileURL: String?

    public var anchorTargetUUID: String?
    public var anchorDirection: AdaptiveAnchorDirection?

    public init(displayUUID: String) {
        self.displayUUID = displayUUID
    }

    public var hasAnyProtection: Bool {
        protectResolution || protectRefreshRate || protectHDR || protectRotation ||
        protectAsMain || protectSDRProfileURL != nil || protectHDRProfileURL != nil ||
        (anchorTargetUUID != nil && anchorDirection != nil)
    }
}

// MARK: - Display Group Models

public enum GroupActivationPolicy: String, Codable, CaseIterable, Sendable {
    case always
    case allMembersPresent
    case anyMembersPresent
    case anyTwoMembersPresent
    case anySyncSourceWithTargetMembersPresent
}

public struct DisplayGroupConfig: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var tagID: Int
    public var name: String
    public var enabled: Bool
    public var activationPolicy: GroupActivationPolicy
    public var memberUUIDs: [String]
    public var syncSourceUUID: String?
    public var synchronizeBrightnessInNits: Bool
    public var synchronizeImageAdjustments: Bool
    public var uiScaleMatching: Bool
    public var layoutProtection: Bool

    public init(
        id: UUID = UUID(),
        tagID: Int = -1001,
        name: String = "默认组",
        enabled: Bool = true,
        activationPolicy: GroupActivationPolicy = .anyTwoMembersPresent,
        memberUUIDs: [String] = [],
        syncSourceUUID: String? = nil,
        synchronizeBrightnessInNits: Bool = true,
        synchronizeImageAdjustments: Bool = false,
        uiScaleMatching: Bool = false,
        layoutProtection: Bool = false
    ) {
        self.id = id
        self.tagID = tagID
        self.name = name
        self.enabled = enabled
        self.activationPolicy = activationPolicy
        self.memberUUIDs = memberUUIDs
        self.syncSourceUUID = syncSourceUUID
        self.synchronizeBrightnessInNits = synchronizeBrightnessInNits
        self.synchronizeImageAdjustments = synchronizeImageAdjustments
        self.uiScaleMatching = uiScaleMatching
        self.layoutProtection = layoutProtection
    }
}

// MARK: - Virtual Screen & Streaming Models

public struct VirtualScreenDefinition: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var vendorID: UInt32
    public var productID: UInt32
    public var serialNumber: UInt32
    public var aspectWidth: Int
    public var aspectHeight: Int
    public var diagonalInches: Double
    public var hiDPI: Bool
    public var refreshRate: Double
    public var useCustomResolutionList: Bool
    public var customResolutions: [String] // e.g. ["3840x2160", "2560x1440", "1920x1080"]
    public var associatedDisplayUUIDs: [String]
    public var mirrorToPhysicalUUID: String?
    public var isConnected: Bool

    public init(
        id: UUID = UUID(),
        name: String = "Helios Virtual Screen",
        vendorID: UInt32 = 0x1E6D,
        productID: UInt32 = 0x9001,
        serialNumber: UInt32 = UInt32.random(in: 10000...99999),
        aspectWidth: Int = 16,
        aspectHeight: Int = 9,
        diagonalInches: Double = 27.0,
        hiDPI: Bool = true,
        refreshRate: Double = 60.0,
        useCustomResolutionList: Bool = false,
        customResolutions: [String] = ["3840x2160", "2560x1440", "1920x1080"],
        associatedDisplayUUIDs: [String] = [],
        mirrorToPhysicalUUID: String? = nil,
        isConnected: Bool = true
    ) {
        self.id = id
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
        self.aspectWidth = aspectWidth
        self.aspectHeight = aspectHeight
        self.diagonalInches = diagonalInches
        self.hiDPI = hiDPI
        self.refreshRate = refreshRate
        self.useCustomResolutionList = useCustomResolutionList
        self.customResolutions = customResolutions
        self.associatedDisplayUUIDs = associatedDisplayUUIDs
        self.mirrorToPhysicalUUID = mirrorToPhysicalUUID
        self.isConnected = isConnected
    }
}

public struct StreamSessionConfig: Identifiable, Codable, Equatable, Sendable {
    public enum SourceKind: String, Codable, Sendable {
        case display
        case window
    }

    public var id: UUID
    public var specifierID: Int
    public var title: String
    public var sourceKind: SourceKind
    public var sourceDisplayID: UInt32?
    public var sourceWindowID: UInt32?
    public var targetDisplayUUID: String?
    public var isPiP: Bool
    public var fpsTarget: Int
    public var showCursor: Bool
    public var flipHorizontal: Bool // Teleprompter mode!
    public var flipVertical: Bool
    public var rotationDegrees: Int // Portrait Sidecar support (90/270)!
    public var integerScaling: Bool
    public var opacity: Double
    public var clickThrough: Bool
    public var alwaysOnTop: Bool
    public var cropNormalizedRect: CGRect? // Partial region crop (0...1)

    public init(
        id: UUID = UUID(),
        specifierID: Int = 1,
        title: String = "PiP Stream",
        sourceKind: SourceKind = .display,
        sourceDisplayID: UInt32? = nil,
        sourceWindowID: UInt32? = nil,
        targetDisplayUUID: String? = nil,
        isPiP: Bool = true,
        fpsTarget: Int = 60,
        showCursor: Bool = true,
        flipHorizontal: Bool = false,
        flipVertical: Bool = false,
        rotationDegrees: Int = 0,
        integerScaling: Bool = false,
        opacity: Double = 1.0,
        clickThrough: Bool = false,
        alwaysOnTop: Bool = true,
        cropNormalizedRect: CGRect? = nil
    ) {
        self.id = id
        self.specifierID = specifierID
        self.title = title
        self.sourceKind = sourceKind
        self.sourceDisplayID = sourceDisplayID
        self.sourceWindowID = sourceWindowID
        self.targetDisplayUUID = targetDisplayUUID
        self.isPiP = isPiP
        self.fpsTarget = fpsTarget
        self.showCursor = showCursor
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.rotationDegrees = rotationDegrees
        self.integerScaling = integerScaling
        self.opacity = opacity
        self.clickThrough = clickThrough
        self.alwaysOnTop = alwaysOnTop
        self.cropNormalizedRect = cropNormalizedRect
    }
}

// MARK: - Per-Display Automation & Custom Software KVM Presets

public enum DisplayLifecycleEvent: String, Codable, CaseIterable, Sendable {
    case onConnect
    case onDisconnect
    case onSleep
    case onWake
}

public struct EventHookRule: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var displayUUID: String? // nil = applies to any display
    public var event: DisplayLifecycleEvent
    public var shellCommand: String?
    public var internalCommand: String?
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        displayUUID: String? = nil,
        event: DisplayLifecycleEvent,
        shellCommand: String? = nil,
        internalCommand: String? = nil,
        enabled: Bool = true
    ) {
        self.id = id
        self.displayUUID = displayUUID
        self.event = event
        self.shellCommand = shellCommand
        self.internalCommand = internalCommand
        self.enabled = enabled
    }
}

/// Custom Enhancement: One-Click Software KVM & Workspace Scene Preset
public struct KVMScenePreset: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var iconSymbol: String
    public var disconnectBuiltInDisplay: Bool
    public var targetDisplayNameLike: String?
    public var ddcInputSourceVCPValue: UInt16? // e.g., 0x1B = USB-C, 0x0F = DP1, 0x11 = HDMI1
    public var targetBrightness: Double?
    public var enableHardwareGrayscaleEInk: Bool
    public var shellScriptAfterSwitch: String?

    public init(
        id: UUID = UUID(),
        name: String,
        iconSymbol: String = "display.2",
        disconnectBuiltInDisplay: Bool = false,
        targetDisplayNameLike: String? = nil,
        ddcInputSourceVCPValue: UInt16? = nil,
        targetBrightness: Double? = nil,
        enableHardwareGrayscaleEInk: Bool = false,
        shellScriptAfterSwitch: String? = nil
    ) {
        self.id = id
        self.name = name
        self.iconSymbol = iconSymbol
        self.disconnectBuiltInDisplay = disconnectBuiltInDisplay
        self.targetDisplayNameLike = targetDisplayNameLike
        self.ddcInputSourceVCPValue = ddcInputSourceVCPValue
        self.targetBrightness = targetBrightness
        self.enableHardwareGrayscaleEInk = enableHardwareGrayscaleEInk
        self.shellScriptAfterSwitch = shellScriptAfterSwitch
    }
}
