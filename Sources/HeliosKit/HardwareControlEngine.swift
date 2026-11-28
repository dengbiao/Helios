import Foundation
import CoreGraphics
import Network
import CHeliosBridge

// MARK: - 1. Apple Silicon DDC/CI Hardware Control

public enum DDCVCPCode: UInt8, CaseIterable, Sendable {
    case restoreFactoryDefaults = 0x04
    case restoreLuminanceContrast = 0x05
    case restoreColorDefaults = 0x08
    case luminance = 0x10
    case contrast = 0x12
    case selectColorPreset = 0x14
    case videoGainRed = 0x16
    case videoGainGreen = 0x18
    case videoGainBlue = 0x1A
    case inputSelect = 0x60
    case audioSpeakerVolume = 0x62
    case videoBlackLevelRed = 0x6C
    case videoBlackLevelGreen = 0x6E
    case videoBlackLevelBlue = 0x70
    case audioMuteScreenBlank = 0x8D
    case powerMode = 0xD6
    case inputSelectAlt = 0xF4

    public static func from(specifier: String) -> UInt8? {
        let trimmed = specifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("0x"), let hex = UInt8(trimmed.dropFirst(2), radix: 16) {
            return hex
        }
        if let dec = UInt8(trimmed) {
            return dec
        }
        switch trimmed.lowercased() {
        case "luminance", "brightness": return Self.luminance.rawValue
        case "contrast": return Self.contrast.rawValue
        case "volume", "audiospeakervolume": return Self.audioSpeakerVolume.rawValue
        case "mute", "audiomutescreenblank": return Self.audioMuteScreenBlank.rawValue
        case "inputselect", "input": return Self.inputSelect.rawValue
        case "inputselectalt": return Self.inputSelectAlt.rawValue
        case "powermode", "powercontrol": return Self.powerMode.rawValue
        case "restorefactorydefaults", "factoryreset": return Self.restoreFactoryDefaults.rawValue
        case "videogainred", "rgain": return Self.videoGainRed.rawValue
        case "videogaingreen", "ggain": return Self.videoGainGreen.rawValue
        case "videogainblue", "bgain": return Self.videoGainBlue.rawValue
        case "videoblacklevelred", "rblack": return Self.videoBlackLevelRed.rawValue
        case "videoblacklevelgreen", "gblack": return Self.videoBlackLevelGreen.rawValue
        case "videoblacklevelblue", "bblack": return Self.videoBlackLevelBlue.rawValue
        default: return nil
        }
    }
}

public struct DDCReadResult: Equatable, Sendable {
    public let vcpCode: UInt8
    public let currentValue: UInt16
    public let maxValue: UInt16
}

public struct DDCCapabilitiesReport: Equatable, Sendable {
    public let rawString: String
    public let modelName: String?
    public let supportedVCPCodes: [UInt8]
    public let discreteValuesByVCP: [UInt8: [UInt8]]
}

public protocol DDCTransport: AnyObject {
    func write(displayID: UInt32, payload: [UInt8], useAlternateAddress: Bool) -> Bool
    func read(displayID: UInt32, subAddress: UInt8, length: Int) -> [UInt8]?
}

public final class LiveAppleSiliconDDCTransport: DDCTransport {
    public init() {}

    public func write(displayID: UInt32, payload: [UInt8], useAlternateAddress: Bool) -> Bool {
        payload.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return false }
            return ODHardwareDDCWrite(displayID, base, UInt32(payload.count), useAlternateAddress)
        }
    }

    public func read(displayID: UInt32, subAddress: UInt8, length: Int) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: length)
        let ok = buffer.withUnsafeMutableBufferPointer { ptr -> Bool in
            guard let base = ptr.baseAddress else { return false }
            return ODHardwareDDCRead(displayID, subAddress, base, UInt32(length))
        }
        return ok ? buffer : nil
    }
}

public final class DDCCIController {
    public let transport: DDCTransport
    private let ioQueue = DispatchQueue(label: "com.helios.ddc.serial", qos: .userInitiated)
    private let coalesceLock = NSLock()
    private var pendingAsyncValues: [String: UInt16] = [:]

    public init(transport: DDCTransport = LiveAppleSiliconDDCTransport()) {
        self.transport = transport
    }

    /// Non-blocking coalesced DDC write for smooth 120fps UI slider dragging (drops intermediate stale frames).
    public func setVCPAsync(displayID: UInt32, vcp: UInt8, value: UInt16, alternateAddress: Bool = false) {
        let key = "\(displayID)-\(vcp)-\(alternateAddress)"
        coalesceLock.lock()
        let alreadyScheduled = (pendingAsyncValues[key] != nil)
        pendingAsyncValues[key] = value
        coalesceLock.unlock()

        guard !alreadyScheduled else { return }
        ioQueue.asyncAfter(deadline: .now() + 0.045) { [weak self] in
            guard let self = self else { return }
            self.coalesceLock.lock()
            let latest = self.pendingAsyncValues.removeValue(forKey: key)
            self.coalesceLock.unlock()
            if let v = latest {
                let pkt = Self.buildSetVCPPacket(vcp: vcp, value: v, useAlternateAddress: alternateAddress)
                _ = self.transport.write(displayID: displayID, payload: pkt, useAlternateAddress: alternateAddress)
            }
        }
    }

    /// Build VESA DDC/CI VCP Set (0x03) payload including 0x6E^subAddr XOR checksum.
    public static func buildSetVCPPacket(vcp: UInt8, value: UInt16, useAlternateAddress: Bool = false) -> [UInt8] {
        let subAddr: UInt8 = useAlternateAddress ? 0x50 : 0x51
        let hi = UInt8((value >> 8) & 0xFF)
        let lo = UInt8(value & 0xFF)
        let body: [UInt8] = [0x84, 0x03, vcp, hi, lo]
        var checksum: UInt8 = 0x6E ^ subAddr
        for b in body { checksum ^= b }
        return body + [checksum]
    }

    /// Build VESA DDC/CI VCP Get (0x01) request packet.
    public static func buildGetVCPPacket(vcp: UInt8) -> [UInt8] {
        let body: [UInt8] = [0x82, 0x01, vcp]
        var checksum: UInt8 = 0x6E ^ 0x51
        for b in body { checksum ^= b }
        return body + [checksum]
    }

    /// Parse 11-byte VESA DDC/CI VCP Reply frame:
    /// `[0x6E, 0x88, 0x02, resultCode, vcpOpcode, typeCode, maxHi, maxLo, curHi, curLo, checksum]`
    /// (Note: on IOAVServiceReadI2C, some monitors omit leading 0x6E and start at 0x88; we handle both!)
    public static func parseGetVCPReply(_ bytes: [UInt8], expectedVCP: UInt8? = nil) -> DDCReadResult? {
        guard bytes.count >= 10 else { return nil }
        let offset: Int
        if bytes[0] == 0x6E && bytes.count >= 11 && (bytes[1] & 0x80) != 0 {
            offset = 1
        } else if (bytes[0] & 0x80) != 0 && bytes[1] == 0x02 {
            offset = 0
        } else {
            return nil
        }

        guard bytes.count >= offset + 9 else { return nil }
        let opcode = bytes[offset + 1]
        let resultCode = bytes[offset + 2]
        let vcp = bytes[offset + 3]
        guard opcode == 0x02, resultCode == 0x00 else { return nil }
        if let exp = expectedVCP, vcp != exp { return nil }

        // Verify XOR checksum when full 11-byte frame is present
        if offset == 1 && bytes.count >= 11 {
            var xorAcc: UInt8 = 0x50
            for i in 0..<10 { xorAcc ^= bytes[i] }
            if xorAcc != bytes[10] {
                return nil
            }
        }

        let maxVal = (UInt16(bytes[offset + 5]) << 8) | UInt16(bytes[offset + 6])
        let curVal = (UInt16(bytes[offset + 7]) << 8) | UInt16(bytes[offset + 8])
        return DDCReadResult(vcpCode: vcp, currentValue: curVal, maxValue: maxVal == 0 ? 100 : maxVal)
    }

    /// Parse standard MCCS Capabilities string: e.g. `(prot(monitor)type(lcd)model(MateView)vcp(02 04 10 12 60(0F 11 1B) 62))`
    public static func parseCapabilitiesString(_ raw: String) -> DDCCapabilitiesReport {
        var modelName: String?
        if let modelRange = raw.range(of: "model(", options: .caseInsensitive) {
            let sub = raw[modelRange.upperBound...]
            if let closeIdx = sub.firstIndex(of: ")") {
                modelName = String(sub[..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        var supported: [UInt8] = []
        var discrete: [UInt8: [UInt8]] = [:]

        if let vcpRange = raw.range(of: "vcp(", options: .caseInsensitive) {
            let tail = raw[vcpRange.upperBound...]
            var depth = 1
            var vcpContent = ""
            for ch in tail {
                if ch == "(" { depth += 1 }
                else if ch == ")" {
                    depth -= 1
                    if depth == 0 { break }
                }
                vcpContent.append(ch)
            }

            let chars = Array(vcpContent)
            var idx = 0
            var lastVCP: UInt8?
            while idx < chars.count {
                let c = chars[idx]
                if c.isWhitespace {
                    idx += 1
                    continue
                }
                if c == "(" {
                    idx += 1
                    var inner = ""
                    var innerDepth = 1
                    while idx < chars.count && innerDepth > 0 {
                        if chars[idx] == "(" { innerDepth += 1 }
                        else if chars[idx] == ")" {
                            innerDepth -= 1
                            if innerDepth == 0 { idx += 1; break }
                        }
                        if innerDepth > 0 { inner.append(chars[idx]) }
                        idx += 1
                    }
                    if let parent = lastVCP {
                        let vals = inner.split(whereSeparator: \.isWhitespace).compactMap { UInt8($0, radix: 16) }
                        discrete[parent] = vals
                    }
                } else if c.isHexDigit {
                    var hexTok = ""
                    while idx < chars.count && chars[idx].isHexDigit {
                        hexTok.append(chars[idx])
                        idx += 1
                    }
                    if let code = UInt8(hexTok, radix: 16) {
                        if !supported.contains(code) {
                            supported.append(code)
                        }
                        lastVCP = code
                    }
                } else {
                    idx += 1
                }
            }
        }

        return DDCCapabilitiesReport(
            rawString: raw,
            modelName: modelName,
            supportedVCPCodes: supported,
            discreteValuesByVCP: discrete
        )
    }

    @discardableResult
    public func setVCP(displayID: UInt32, vcp: UInt8, value: UInt16, alternateAddress: Bool = false) -> Bool {
        ioQueue.sync {
            let pkt = Self.buildSetVCPPacket(vcp: vcp, value: value, useAlternateAddress: alternateAddress)
            return transport.write(displayID: displayID, payload: pkt, useAlternateAddress: alternateAddress)
        }
    }

    public func getVCP(displayID: UInt32, vcp: UInt8) -> DDCReadResult? {
        ioQueue.sync {
            let req = Self.buildGetVCPPacket(vcp: vcp)
            guard transport.write(displayID: displayID, payload: req, useAlternateAddress: false),
                  let reply = transport.read(displayID: displayID, subAddress: 0x51, length: 11) else {
                return nil
            }
            return Self.parseGetVCPReply(reply, expectedVCP: vcp)
        }
    }

    public func readCapabilitiesString(displayID: UInt32) -> String? {
        ioQueue.sync {
            var assembled = Data()
            var offset: UInt16 = 0
            for _ in 0..<12 {
                let hi = UInt8((offset >> 8) & 0xFF)
                let lo = UInt8(offset & 0xFF)
                let body: [UInt8] = [0x83, 0xF3, hi, lo]
                var chk: UInt8 = 0x6E ^ 0x51
                for b in body { chk ^= b }
                guard transport.write(displayID: displayID, payload: body + [chk], useAlternateAddress: false),
                      let reply = transport.read(displayID: displayID, subAddress: 0x51, length: 38),
                      reply.count >= 6 else {
                    break
                }
                let startIdx = (reply[0] == 0x6E) ? 1 : 0
                let lenByte = Int(reply[startIdx] & 0x7F)
                guard lenByte > 3, reply[startIdx + 1] == 0xE3 else { break }
                let chunkLen = min(lenByte - 3, reply.count - (startIdx + 4) - 1)
                if chunkLen <= 0 { break }
                let chunk = reply[(startIdx + 4)..<(startIdx + 4 + chunkLen)]
                assembled.append(contentsOf: chunk)
                offset += UInt16(chunkLen)
                if chunkLen < 32 { break }
            }
            guard !assembled.isEmpty else { return nil }
            return String(data: assembled, encoding: .ascii)?.trimmingCharacters(in: .controlCharacters)
        }
    }

    public func switchInputSource(displayID: UInt32, inputValue: UInt16, isLGAlternate: Bool = false) -> Bool {
        let code: UInt8 = isLGAlternate ? DDCVCPCode.inputSelectAlt.rawValue : DDCVCPCode.inputSelect.rawValue
        return setVCP(displayID: displayID, vcp: code, value: inputValue, alternateAddress: isLGAlternate)
    }

    public func powerOffDisplay(displayID: UInt32) -> Bool {
        setVCP(displayID: displayID, vcp: DDCVCPCode.powerMode.rawValue, value: 0x04)
    }

    public func factoryResetDisplay(displayID: UInt32) -> Bool {
        setVCP(displayID: displayID, vcp: DDCVCPCode.restoreFactoryDefaults.rawValue, value: 0x01)
    }
}

// MARK: - 2. Driverless HDMI-CEC over DisplayPort AUX DPCD Tunneling (0x03000+)

public enum CECLogicalAddress: UInt8, CaseIterable, Sendable {
    case tv = 0
    case recording1 = 1
    case recording2 = 2
    case tuner1 = 3
    case playback1 = 4
    case audioSystem = 5
    case playback2 = 8
    case broadcast = 15

    public static func from(nameOrInt: String) -> CECLogicalAddress {
        if let n = UInt8(nameOrInt), let addr = CECLogicalAddress(rawValue: n) {
            return addr
        }
        switch nameOrInt.lowercased() {
        case "tv": return .tv
        case "audiosystem", "avr", "soundbar": return .audioSystem
        case "playback1": return .playback1
        case "broadcast": return .broadcast
        default: return .tv
        }
    }
}

public enum CECCommandAction: Equatable, Sendable {
    case volumeUp(steps: Int)
    case volumeDown(steps: Int)
    case mute
    case standby
    case wake
    case activeSource(physicalAddressHi: UInt8, physicalAddressLo: UInt8)
    case remoteKey(code: UInt8)

    public static func parse(_ spec: String) -> CECCommandAction? {
        let lower = spec.lowercased()
        if lower == "volumeup" { return .volumeUp(steps: 1) }
        if lower == "volumedown" { return .volumeDown(steps: 1) }
        if lower.hasPrefix("volume+"), let s = Int(lower.dropFirst(7)) { return .volumeUp(steps: max(1, s)) }
        if lower.hasPrefix("volume-"), let s = Int(lower.dropFirst(7)) { return .volumeDown(steps: max(1, s)) }
        if lower == "mute" { return .mute }
        if lower == "standby" { return .standby }
        if lower == "wake" { return .wake }
        if lower == "input" || lower == "input:mac" {
            return .activeSource(physicalAddressHi: 0x10, physicalAddressLo: 0x00)
        }
        if lower.hasPrefix("input:") {
            let addrPart = String(lower.dropFirst(6))
            let nibbles = addrPart.split(separator: ".").compactMap { UInt8($0, radix: 16) }
            let n0 = nibbles.count > 0 ? (nibbles[0] & 0x0F) : 1
            let n1 = nibbles.count > 1 ? (nibbles[1] & 0x0F) : 0
            let n2 = nibbles.count > 2 ? (nibbles[2] & 0x0F) : 0
            let n3 = nibbles.count > 3 ? (nibbles[3] & 0x0F) : 0
            return .activeSource(physicalAddressHi: (n0 << 4) | n1, physicalAddressLo: (n2 << 4) | n3)
        }
        let keyMap: [String: UInt8] = [
            "select": 0x00, "up": 0x01, "down": 0x02, "left": 0x03, "right": 0x04,
            "rootmenu": 0x09, "setupmenu": 0x0A, "contentsmenu": 0x0B, "exit": 0x0D
        ]
        if let key = keyMap[lower] {
            return .remoteKey(code: key)
        }
        return nil
    }
}

public protocol DPCDTransport: AnyObject {
    func readDPCD(displayID: UInt32, address: UInt32, length: Int) -> [UInt8]?
    func writeDPCD(displayID: UInt32, address: UInt32, data: [UInt8]) -> Bool
}

public final class LiveAppleSiliconDPCDTransport: DPCDTransport {
    public init() {}

    public func readDPCD(displayID: UInt32, address: UInt32, length: Int) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: length)
        let ok = buf.withUnsafeMutableBufferPointer { ptr -> Bool in
            guard let base = ptr.baseAddress else { return false }
            return ODHardwareReadDPCD(displayID, address, base, UInt32(length))
        }
        return ok ? buf : nil
    }

    public func writeDPCD(displayID: UInt32, address: UInt32, data: [UInt8]) -> Bool {
        data.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return false }
            return ODHardwareWriteDPCD(displayID, address, base, UInt32(data.count))
        }
    }
}

public final class DPCDCECController {
    public let transport: DPCDTransport
    public let sourceLogicalAddress: UInt8 = 0x04 // Playback Device 1

    public init(transport: DPCDTransport = LiveAppleSiliconDPCDTransport()) {
        self.transport = transport
    }

    /// Encode raw HDMI-CEC frame(s) for a high-level CECCommandAction!
    public static func encodeCECFrames(
        action: CECCommandAction,
        source: UInt8 = 0x04,
        destination: CECLogicalAddress = .tv
    ) -> [[UInt8]] {
        let header = ((source & 0x0F) << 4) | (destination.rawValue & 0x0F)
        let broadcastHeader = ((source & 0x0F) << 4) | 0x0F

        switch action {
        case .volumeUp(let steps):
            var frames: [[UInt8]] = []
            for _ in 0..<steps {
                frames.append([header, 0x44, 0x41]) // User Control Pressed: Volume Up
                frames.append([header, 0x45])       // User Control Released
            }
            return frames
        case .volumeDown(let steps):
            var frames: [[UInt8]] = []
            for _ in 0..<steps {
                frames.append([header, 0x44, 0x42]) // User Control Pressed: Volume Down
                frames.append([header, 0x45])
            }
            return frames
        case .mute:
            return [[header, 0x44, 0x43], [header, 0x45]]
        case .standby:
            return [[header, 0x36]]
        case .wake:
            return [[header, 0x04]] // Image View On
        case .activeSource(let hi, let lo):
            return [
                [(source << 4) | CECLogicalAddress.tv.rawValue, 0x04], // Image View On
                [broadcastHeader, 0x82, hi, lo]                        // Active Source broadcast
            ]
        case .remoteKey(let code):
            return [[header, 0x44, code], [header, 0x45]]
        }
    }

    /// Check DPCD 0x03000 bit 0 (CEC_TUNNELING_CAPABLE) and transmit frames via DPCD 0x03010..0x0301F + 0x03002 trigger!
    public func sendCEC(displayID: UInt32, action: CECCommandAction, destination: CECLogicalAddress = .tv) -> Bool {
        // Enable CEC tunneling in DPCD 0x03001 = 0x01
        _ = transport.writeDPCD(displayID: displayID, address: 0x03001, data: [0x01])
        let frames = Self.encodeCECFrames(action: action, source: sourceLogicalAddress, destination: destination)
        var allSucceeded = true
        for frame in frames where !frame.isEmpty && frame.count <= 16 {
            let okBuf = transport.writeDPCD(displayID: displayID, address: 0x03010, data: frame)
            // 0x03002: lower 4 bits = length-1, bit 7 = SEND_MESSAGE trigger (0x80)
            let txInfo: UInt8 = 0x80 | UInt8((frame.count - 1) & 0x0F)
            let okTrig = transport.writeDPCD(displayID: displayID, address: 0x03002, data: [txInfo])
            if !okBuf || !okTrig {
                allSucceeded = false
            }
        }
        return allSucceeded
    }

    public func probeCECReport(displayID: UInt32) -> String {
        guard let capBytes = transport.readDPCD(displayID: displayID, address: 0x03000, length: 4) else {
            return "DPCD AUX CEC Tunneling: Not reachable on DisplayID \(displayID)"
        }
        let capable = (capBytes[0] & 0x01) != 0
        let snooping = (capBytes[0] & 0x02) != 0
        return """
        === HDMI-CEC over DisplayPort AUX Report ===
        DisplayID: \(displayID)
        DPCD 0x03000 Raw: \(capBytes.map { String(format: "%02X", $0) }.joined(separator: " "))
        CEC Tunneling Capable: \(capable ? "YES" : "NO")
        CEC Snooping Capable: \(snooping ? "YES" : "NO")
        Tunneling Enabled (0x03001): \((capBytes[1] & 0x01) != 0 ? "ON" : "OFF")
        """
    }
}

// MARK: - 3. Smart TV & AV Receiver Network Controller (LG webOS, Samsung Tizen, Philips, Yamaha + WoL)

public enum NetworkControllerBrand: String, Codable, CaseIterable, Sendable {
    case lgWebOS = "LG webOS"
    case samsungTizen = "Samsung Tizen"
    case philipsAndroidTV = "Philips Android TV"
    case yamahaAVR = "Yamaha AV Receiver"
}

public struct NetworkDeviceConfig: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var brand: NetworkControllerBrand
    public var host: String
    public var macAddress: String?
    public var associatedDisplayUUID: String?
    public var clientKey: String?

    public init(
        id: UUID = UUID(),
        name: String,
        brand: NetworkControllerBrand,
        host: String,
        macAddress: String? = nil,
        associatedDisplayUUID: String? = nil,
        clientKey: String? = nil
    ) {
        self.id = id
        self.name = name
        self.brand = brand
        self.host = host
        self.macAddress = macAddress
        self.associatedDisplayUUID = associatedDisplayUUID
        self.clientKey = clientKey
    }
}

public final class NetworkDeviceController: ObservableObject {
    @Published public var configuredDevices: [NetworkDeviceConfig] = []

    public init() {}

    /// Build standard 102-byte Wake-on-LAN Magic Packet (`6x 0xFF` + `16x 6-byte MAC`).
    public static func buildWakeOnLANPacket(macAddress: String) -> Data? {
        let hexParts = macAddress
            .replacingOccurrences(of: "-", with: ":")
            .split(separator: ":")
            .compactMap { UInt8($0, radix: 16) }
        guard hexParts.count == 6 else { return nil }
        var packet = Data(repeating: 0xFF, count: 6)
        for _ in 0..<16 {
            packet.append(contentsOf: hexParts)
        }
        return packet
    }

    /// Build protocol-specific command payload/URL for LG webOS, Samsung Tizen, Philips JointSpace, and Yamaha YXC!
    public static func buildNetworkCommandPayload(
        device: NetworkDeviceConfig,
        command: String,
        intValue: Int? = nil,
        stringValue: String? = nil
    ) -> (endpointURL: String, method: String, body: String?) {
        switch device.brand {
        case .lgWebOS:
            let uri: String
            var payloadObj: [String: Any] = [:]
            switch command {
            case "setVolume":
                uri = "ssap://audio/setVolume"
                payloadObj["volume"] = max(0, min(100, intValue ?? 50))
            case "mute":
                uri = "ssap://audio/setMute"
                payloadObj["mute"] = (intValue ?? 1) != 0
            case "powerOff":
                uri = "ssap://system/turnOff"
            case "switchInput":
                uri = "ssap://tv/switchInput"
                payloadObj["inputId"] = stringValue ?? "HDMI_1"
            default:
                uri = "ssap://system.notifications/createToast"
                payloadObj["message"] = command
            }
            let msg: [String: Any] = [
                "id": "helios_\(Int.random(in: 1000...9999))",
                "type": "request",
                "uri": uri,
                "payload": payloadObj
            ]
            let data = (try? JSONSerialization.data(withJSONObject: msg)) ?? Data()
            return ("ws://\(device.host):3000", "WEBSOCKET", String(data: data, encoding: .utf8))

        case .samsungTizen:
            let keyMap: [String: String] = [
                "volumeUp": "KEY_VOLUP",
                "volumeDown": "KEY_VOLDOWN",
                "mute": "KEY_MUTE",
                "powerOff": "KEY_POWER",
                "switchInput": stringValue ?? "KEY_HDMI1",
                "up": "KEY_UP", "down": "KEY_DOWN", "left": "KEY_LEFT", "right": "KEY_RIGHT", "select": "KEY_ENTER"
            ]
            let key = keyMap[command] ?? command
            let appNameB64 = Data("Helios".utf8).base64EncodedString()
            let msg: [String: Any] = [
                "method": "ms.remote.control",
                "params": [
                    "Cmd": "Click",
                    "DataOfCmd": key,
                    "Option": "false",
                    "TypeOfRemote": "SendRemoteKey"
                ]
            ]
            let data = (try? JSONSerialization.data(withJSONObject: msg)) ?? Data()
            return (
                "ws://\(device.host):8001/api/v2/channels/samsung.remote.control?name=\(appNameB64)",
                "WEBSOCKET",
                String(data: data, encoding: .utf8)
            )

        case .philipsAndroidTV:
            if command == "setVolume" {
                let body = "{\"muted\":false,\"current\":\(max(0, min(60, intValue ?? 20)))}"
                return ("http://\(device.host):1925/6/audio/volume", "POST", body)
            } else {
                let body = "{\"key\":\"\(stringValue ?? "Standby")\"}"
                return ("http://\(device.host):1925/6/input/key", "POST", body)
            }

        case .yamahaAVR:
            switch command {
            case "setVolume":
                return ("http://\(device.host)/YamahaExtendedControl/v1/main/setVolume?volume=\(intValue ?? 40)", "GET", nil)
            case "mute":
                let flag = ((intValue ?? 1) != 0) ? "true" : "false"
                return ("http://\(device.host)/YamahaExtendedControl/v1/main/setMute?enable=\(flag)", "GET", nil)
            case "powerOff":
                return ("http://\(device.host)/YamahaExtendedControl/v1/main/setPower?power=standby", "GET", nil)
            case "switchInput":
                return ("http://\(device.host)/YamahaExtendedControl/v1/main/setInput?input=\(stringValue ?? "hdmi1")", "GET", nil)
            default:
                return ("http://\(device.host)/YamahaExtendedControl/v1/main/getStatus", "GET", nil)
            }
        }
    }

    public func sendCommand(
        to device: NetworkDeviceConfig,
        command: String,
        intValue: Int? = nil,
        stringValue: String? = nil
    ) async -> Bool {
        let spec = Self.buildNetworkCommandPayload(device: device, command: command, intValue: intValue, stringValue: stringValue)
        guard let url = URL(string: spec.endpointURL) else { return false }

        if spec.method == "WEBSOCKET" {
            let ws = URLSession.shared.webSocketTask(with: url)
            ws.resume()
            defer { ws.cancel(with: .goingAway, reason: nil) }
            if let text = spec.body {
                do {
                    try await ws.send(.string(text))
                    return true
                } catch {
                    return false
                }
            }
            return false
        } else {
            var req = URLRequest(url: url, timeoutInterval: 2.5)
            req.httpMethod = spec.method
            if let body = spec.body {
                req.httpBody = Data(body.utf8)
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            do {
                let (_, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
                return (200..<300).contains(code)
            } catch {
                return false
            }
        }
    }

    public func sendWakeOnLAN(macAddress: String) {
        guard let packet = Self.buildWakeOnLANPacket(macAddress: macAddress) else { return }
        let conn = NWConnection(host: "255.255.255.255", port: 9, using: .udp)
        conn.start(queue: .global(qos: .utility))
        conn.send(content: packet, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}
