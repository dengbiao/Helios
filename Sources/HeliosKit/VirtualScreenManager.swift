import Foundation
import CoreGraphics
import CHeliosBridge

public enum VirtualScreenError: LocalizedError, Equatable {
    case unsupportedOnSystem
    case creationFailed(String)
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedOnSystem:
            return "当前系统不支持 CGVirtualDisplay 虚拟屏幕接口。"
        case .creationFailed(let name):
            return "创建虚拟屏幕「\(name)」失败。"
        case .notFound(let selector):
            return "未找到虚拟屏幕: \(selector)"
        }
    }
}

public final class VirtualScreenManager: ObservableObject {
    @Published public private(set) var definitions: [VirtualScreenDefinition] = []
    @Published public private(set) var activeDisplayIDsByDefID: [UUID: UInt32] = [:]

    private var liveInstances: [UUID: ODVirtualDisplayInstance] = [:]

    public init() {}

    public var isSupported: Bool {
        ODVirtualDisplayInstance.isSupported()
    }

    /// Calculate physical screen size in millimeters from aspect ratio and diagonal inches.
    public static func computeMillimeters(aspectWidth: Int, aspectHeight: Int, diagonalInches: Double) -> CGSize {
        let aw = Double(max(1, aspectWidth))
        let ah = Double(max(1, aspectHeight))
        let diagRatio = hypot(aw, ah)
        let diagMM = max(10.0, diagonalInches) * 25.4
        return CGSize(
            width: (aw / diagRatio) * diagMM,
            height: (ah / diagRatio) * diagMM
        )
    }

    /// Generate mode pixel dimensions either from explicit `"WIDTHxHEIGHT"` strings or aspect-ratio multipliers.
    public static func buildModeSpecs(for def: VirtualScreenDefinition) -> [ODVirtualModeSpec] {
        var pairs: [(Int, Int)] = []
        if def.useCustomResolutionList && !def.customResolutions.isEmpty {
            for token in def.customResolutions {
                let parts = token.lowercased().split(separator: "x")
                if parts.count == 2, let w = Int(parts[0].trimmingCharacters(in: .whitespaces)),
                   let h = Int(parts[1].trimmingCharacters(in: .whitespaces)),
                   w >= 640, h >= 480 {
                    pairs.append((w, h))
                }
            }
        }

        if pairs.isEmpty {
            // Generate clean stepped resolutions matching the aspect ratio (including 2x HiDPI backing sizes!)
            let g = gcd(def.aspectWidth, def.aspectHeight)
            let rw = def.aspectWidth / g
            let rh = def.aspectHeight / g
            let targetWidths = [5120, 3840, 3200, 2560, 1920, 1600, 1280]
            for tw in targetWidths {
                let mult = max(1, Int((Double(tw) / Double(rw)).rounded()))
                let w = rw * mult
                let h = rh * mult
                if w >= 1024 && w <= 7680 && h >= 600 && h <= 4320 {
                    if !pairs.contains(where: { $0.0 == w && $0.1 == h }) {
                        pairs.append((w, h))
                    }
                }
            }
        }

        // When hiDPI is enabled on CGVirtualDisplaySettings, macOS exposes half-dimension HiDPI logical modes automatically
        // if both 2x and 1x pixel modes exist in the descriptor!
        var expandedPairs: [(Int, Int)] = []
        for (w, h) in pairs {
            if !expandedPairs.contains(where: { $0.0 == w && $0.1 == h }) {
                expandedPairs.append((w, h))
            }
            if def.hiDPI && w * 2 <= 7680 && h * 2 <= 4320 {
                let w2 = w * 2, h2 = h * 2
                if !expandedPairs.contains(where: { $0.0 == w2 && $0.1 == h2 }) {
                    expandedPairs.append((w2, h2))
                }
            }
        }
        expandedPairs.sort { $0.0 > $1.0 }

        let rate = max(24.0, min(240.0, def.refreshRate))
        return expandedPairs.map { ODVirtualModeSpec(width: UInt32($0.0), height: UInt32($0.1), refreshRate: rate) }
    }

    @discardableResult
    public func createVirtualScreen(_ definition: VirtualScreenDefinition, connectImmediately: Bool = true) throws -> VirtualScreenDefinition {
        var def = definition
        def.isConnected = connectImmediately
        definitions.append(def)
        if connectImmediately {
            try instantiateVirtualDisplay(for: def)
        }
        return def
    }

    private func instantiateVirtualDisplay(for def: VirtualScreenDefinition) throws {
        guard isSupported else { throw VirtualScreenError.unsupportedOnSystem }
        let specs = Self.buildModeSpecs(for: def)
        let maxW = specs.map(\.width).max() ?? 3840
        let maxH = specs.map(\.height).max() ?? 2160
        let mm = Self.computeMillimeters(
            aspectWidth: def.aspectWidth,
            aspectHeight: def.aspectHeight,
            diagonalInches: def.diagonalInches
        )

        guard let inst = ODVirtualDisplayInstance(
            name: def.name,
            vendorID: def.vendorID,
            productID: def.productID,
            serialNum: def.serialNumber,
            sizeInMillimeters: mm,
            maxPixelsWide: maxW,
            maxPixelsHigh: maxH,
            hiDPI: def.hiDPI,
            rotation: 0,
            modes: specs
        ), inst.displayID != kCGNullDirectDisplay else {
            throw VirtualScreenError.creationFailed(def.name)
        }

        liveInstances[def.id] = inst
        activeDisplayIDsByDefID[def.id] = inst.displayID
        ConsoleLogger.shared.log(.info, category: "VirtualScreen", "已创建虚拟屏幕「\(def.name)」(DisplayID=\(inst.displayID))")
    }

    public func setVirtualScreenConnected(id: UUID, connected: Bool, topology: DisplayTopologyManager? = nil) throws {
        guard let idx = definitions.firstIndex(where: { $0.id == id }) else {
            throw VirtualScreenError.notFound(id.uuidString)
        }
        definitions[idx].isConnected = connected
        if connected {
            if liveInstances[id] == nil {
                try instantiateVirtualDisplay(for: definitions[idx])
            }
            if let mirrorTargetUUID = definitions[idx].mirrorToPhysicalUUID,
               let vdID = activeDisplayIDsByDefID[id],
               let topo = topology,
               let phys = topo.resolveDisplay(uuid: mirrorTargetUUID) {
                try? topo.backend.setMirror(sourceDisplayID: phys.displayID, masterDisplayID: vdID)
            }
        } else {
            if let mirrorTargetUUID = definitions[idx].mirrorToPhysicalUUID,
               let topo = topology,
               let phys = topo.resolveDisplay(uuid: mirrorTargetUUID) {
                try? topo.backend.setMirror(sourceDisplayID: phys.displayID, masterDisplayID: nil)
            }
            liveInstances.removeValue(forKey: id)
            activeDisplayIDsByDefID.removeValue(forKey: id)
            ConsoleLogger.shared.log(.info, category: "VirtualScreen", "已断开虚拟屏幕「\(definitions[idx].name)」")
        }
        topology?.refresh()
    }

    public func discardVirtualScreen(id: UUID, topology: DisplayTopologyManager? = nil) {
        try? setVirtualScreenConnected(id: id, connected: false, topology: topology)
        definitions.removeAll { $0.id == id }
    }

    public func discardAll(topology: DisplayTopologyManager? = nil) {
        let ids = definitions.map(\.id)
        for id in ids {
            discardVirtualScreen(id: id, topology: topology)
        }
    }

    /// Reconcile associated physical displays: auto-connect/disconnect virtual screen when associated monitor appears/disappears.
    public func syncAssociations(topology: DisplayTopologyManager) {
        let onlineUUIDs = Set(topology.displays.filter(\.isOnline).map(\.uuid))
        for def in definitions where !def.associatedDisplayUUIDs.isEmpty {
            let shouldBeActive = def.associatedDisplayUUIDs.contains { onlineUUIDs.contains($0) }
            let currentlyActive = liveInstances[def.id] != nil
            if shouldBeActive != currentlyActive {
                try? setVirtualScreenConnected(id: def.id, connected: shouldBeActive, topology: topology)
            }
        }
    }

    /// Generate standard macOS Display Override PropertyList XML data for custom scaled HiDPI resolutions.
    public static func generateDisplayOverridePlistData(
        vendorID: UInt32,
        productID: UInt32,
        productName: String,
        scaledResolutions: [(width: Int, height: Int)]
    ) throws -> Data {
        var encodedResolutions: [Data] = []
        for (w, h) in scaledResolutions {
            // macOS scale-resolutions format: 16-byte or 20-byte big-endian [width, height, 1 (HiDPI flag), 0x00200000]
            var words: [UInt32] = [
                UInt32(w * 2).bigEndian,
                UInt32(h * 2).bigEndian,
                UInt32(1).bigEndian,
                UInt32(0x00200000).bigEndian
            ]
            let data = Data(bytes: &words, count: words.count * MemoryLayout<UInt32>.size)
            encodedResolutions.append(data)

            var words1x: [UInt32] = [
                UInt32(w).bigEndian,
                UInt32(h).bigEndian,
                UInt32(1).bigEndian
            ]
            encodedResolutions.append(Data(bytes: &words1x, count: words1x.count * MemoryLayout<UInt32>.size))
        }

        let dict: [String: Any] = [
            "DisplayProductName": productName,
            "DisplayVendorID": Int(vendorID),
            "DisplayProductID": Int(productID),
            "scale-resolutions": encodedResolutions
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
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
