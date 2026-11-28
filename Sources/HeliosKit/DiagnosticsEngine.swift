import Foundation
import CoreGraphics
import CHeliosBridge

// MARK: - Professional Link Diagnostics: EDID 1.4/CTA-861, DPCD, VESA DSC 1.2a PPS & VMM7100 Reset

public struct DecodedEDIDInfo: Equatable, Sendable {
    public let manufacturerCode: String
    public let productCode: UInt16
    public let serialNumber: UInt32
    public let manufactureWeek: Int
    public let manufactureYear: Int
    public let edidVersion: String
    public let widthCM: Int
    public let heightCM: Int
    public let monitorName: String?
    public let alphanumericSerial: String?
    public let minVerticalHz: Int?
    public let maxVerticalHz: Int?
    public let maxPixelClockMHz: Int?
    public let extensionBlockCount: Int
    public let supportsHDRStaticMetadata: Bool
    public let checksumValid: Bool
}

public struct DecodedDSCPPSInfo: Equatable, Sendable {
    public let dscVersionMajor: Int
    public let dscVersionMinor: Int
    public let bitsPerComponent: Int
    public let bitsPerPixel: Double
    public let lineBufferDepth: Int
    public let blockPredEnable: Bool
    public let convertRGB: Bool
    public let simple422: Bool
    public let native422: Bool
    public let native420: Bool
    public let picHeight: Int
    public let picWidth: Int
    public let sliceHeight: Int
    public let sliceWidth: Int
}

public final class DisplayDiagnosticsEngine {
    public init() {}

    // MARK: 1. Full Binary EDID 1.4 + CTA-861 Decoder

    public static func decodeEDID(_ data: Data) -> DecodedEDIDInfo? {
        guard data.count >= 128 else { return nil }
        let b = [UInt8](data)
        // Verify 8-byte EDID header: 00 FF FF FF FF FF FF 00
        let headerExpected: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]
        guard Array(b[0..<8]) == headerExpected else { return nil }

        // 3-character compressed ASCII ISA PNP Vendor ID at bytes 8..9
        let mfgWord = (UInt16(b[8]) << 8) | UInt16(b[9])
        let c1 = Character(UnicodeScalar(UInt8(((mfgWord >> 10) & 0x1F) + 64)))
        let c2 = Character(UnicodeScalar(UInt8(((mfgWord >> 5) & 0x1F) + 64)))
        let c3 = Character(UnicodeScalar(UInt8((mfgWord & 0x1F) + 64)))
        let mfgCode = String([c1, c2, c3])

        let prodCode = UInt16(b[10]) | (UInt16(b[11]) << 8)
        let serial = UInt32(b[12]) | (UInt32(b[13]) << 8) | (UInt32(b[14]) << 16) | (UInt32(b[15]) << 24)
        let week = Int(b[16])
        let year = 1990 + Int(b[17])
        let version = "\(b[18]).\(b[19])"
        let widthCM = Int(b[21])
        let heightCM = Int(b[22])

        // Parse four 18-byte descriptor blocks at offsets 54, 72, 90, 108
        var monitorName: String?
        var alphaSerial: String?
        var minVHz: Int?
        var maxVHz: Int?
        var maxPclk: Int?

        for offset in stride(from: 54, through: 108, by: 18) {
            if b[offset] == 0 && b[offset + 1] == 0 && b[offset + 2] == 0 {
                let tag = b[offset + 3]
                let textBytes = b[(offset + 5)..<(offset + 18)].prefix { $0 != 0x0A && $0 != 0x00 }
                if tag == 0xFC {
                    monitorName = String(bytes: textBytes, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if tag == 0xFF {
                    alphaSerial = String(bytes: textBytes, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if tag == 0xFD {
                    minVHz = Int(b[offset + 5])
                    maxVHz = Int(b[offset + 6])
                    maxPclk = Int(b[offset + 9]) * 10
                }
            }
        }

        let extCount = Int(b[126])
        var sum: UInt8 = 0
        for i in 0..<128 { sum = sum &+ b[i] }
        let checksumValid = (sum == 0)

        // Check CTA-861 extension block (tag 0x02) for HDR Static Metadata Data Block (Extended Tag = 0x06)
        var supportsHDR = false
        if data.count >= 256 && b[128] == 0x02 {
            let dtdStart = Int(b[130])
            var idx = 132
            while idx < min(128 + dtdStart, 255) {
                let headerByte = b[idx]
                let tagCode = (headerByte >> 5) & 0x07
                let blkLen = Int(headerByte & 0x1F)
                if tagCode == 0x07 && idx + 1 < 256 && b[idx + 1] == 0x06 {
                    supportsHDR = true
                    break
                }
                idx += 1 + blkLen
            }
        }

        return DecodedEDIDInfo(
            manufacturerCode: mfgCode,
            productCode: prodCode,
            serialNumber: serial,
            manufactureWeek: week,
            manufactureYear: year,
            edidVersion: version,
            widthCM: widthCM,
            heightCM: heightCM,
            monitorName: monitorName,
            alphanumericSerial: alphaSerial,
            minVerticalHz: minVHz,
            maxVerticalHz: maxVHz,
            maxPixelClockMHz: maxPclk,
            extensionBlockCount: extCount,
            supportsHDRStaticMetadata: supportsHDR,
            checksumValid: checksumValid
        )
    }

    public func generateEDIDReport(for display: DisplayDevice) -> String {
        let i2cData = ODHardwareReadI2CEDID(display.displayID)
        let coreInfo = ODCopyCoreDisplayInfoDictionary(display.displayID)
        let osData = coreInfo?["IODisplayEDID"] as? Data
        guard let edid = i2cData ?? osData else {
            return "EDID unavailable for \(display.name) (DisplayID=\(display.displayID))."
        }

        let sourceLabel = (i2cData != nil) ? "Hardware I2C (IOAVServiceCopyEDID)" : "macOS CoreDisplay Cached EDID"
        var lines = [
            "=== EDID Report: \(display.name) ===",
            "Source: \(sourceLabel) (\(edid.count) bytes)"
        ]
        if let decoded = Self.decodeEDID(edid) {
            lines.append("Manufacturer: \(decoded.manufacturerCode) | Product: 0x\(String(format: "%04X", decoded.productCode)) | Serial: \(decoded.serialNumber)")
            lines.append("EDID Version: \(decoded.edidVersion) | Manufactured: Week \(decoded.manufactureWeek), \(decoded.manufactureYear)")
            lines.append("Physical Size: \(decoded.widthCM) cm × \(decoded.heightCM) cm")
            if let name = decoded.monitorName { lines.append("Descriptor Name: \(name)") }
            if let sn = decoded.alphanumericSerial { lines.append("Alphanumeric S/N: \(sn)") }
            if let minV = decoded.minVerticalHz, let maxV = decoded.maxVerticalHz, let pclk = decoded.maxPixelClockMHz {
                lines.append("Timing Limits: \(minV)-\(maxV) Hz | Max Pixel Clock: \(pclk) MHz")
            }
            lines.append("CTA-861 Extensions: \(decoded.extensionBlockCount) | HDR Static Metadata: \(decoded.supportsHDRStaticMetadata ? "YES" : "NO") | Checksum Valid: \(decoded.checksumValid)")
        }
        lines.append("\nRaw Hex Dump:")
        lines.append(Self.formatHexDump(Array(edid), baseAddress: 0, omitZeroLines: false))
        return lines.joined(separator: "\n")
    }

    // MARK: 2. VESA DSC 1.2a 128-Byte Picture Parameter Set (PPS) Decoder

    public static func decodeDSCPPS(_ pps: [UInt8]) -> DecodedDSCPPSInfo? {
        guard pps.count >= 16 else { return nil }
        let major = Int((pps[0] >> 4) & 0x0F)
        let minor = Int(pps[0] & 0x0F)
        let bpc = Int((pps[3] >> 4) & 0x0F)
        let lineBuf = Int(pps[3] & 0x0F)

        let blockPred = (pps[4] & 0x20) != 0
        let convertRGB = (pps[4] & 0x10) != 0
        let simple422 = (pps[4] & 0x08) != 0
        let bppFixed10 = (Int(pps[4] & 0x03) << 8) | Int(pps[5])
        let bpp = Double(bppFixed10) / 16.0

        let picHeight = (Int(pps[6]) << 8) | Int(pps[7])
        let picWidth = (Int(pps[8]) << 8) | Int(pps[9])
        let sliceHeight = (Int(pps[10]) << 8) | Int(pps[11])
        let sliceWidth = (Int(pps[12]) << 8) | Int(pps[13])

        let native422 = pps.count > 88 ? ((pps[88] & 0x01) != 0) : false
        let native420 = pps.count > 88 ? ((pps[88] & 0x02) != 0) : false

        return DecodedDSCPPSInfo(
            dscVersionMajor: major,
            dscVersionMinor: minor,
            bitsPerComponent: bpc,
            bitsPerPixel: bpp,
            lineBufferDepth: lineBuf,
            blockPredEnable: blockPred,
            convertRGB: convertRGB,
            simple422: simple422,
            native422: native422,
            native420: native420,
            picHeight: picHeight,
            picWidth: picWidth,
            sliceHeight: sliceHeight,
            sliceWidth: sliceWidth
        )
    }

    public func generateDPCDReport(for display: DisplayDevice, dpcdTransport: DPCDTransport = LiveAppleSiliconDPCDTransport()) -> String {
        let linkInfo = ODHardwareGetLinkInfo(display.displayID)
        let regPath: String = withUnsafePointer(to: linkInfo.registryPath) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: 512) { String(cString: $0) }
        }

        var lines = [
            "=== DisplayPort Configuration Data (DPCD) & Link Report: \(display.name) ===",
            "IORegistry Framebuffer: \(regPath.isEmpty ? "N/A" : regPath)",
            "Bits Per Component: \(linkInfo.bitsPerComponent) bpc | GPU Dithering: \(linkInfo.ditherEnabled.boolValue ? "ON" : "OFF")"
        ]

        if let baseBlock = dpcdTransport.readDPCD(displayID: display.displayID, address: 0x00000, length: 16) {
            let revMajor = (baseBlock[0] >> 4) & 0x0F
            let revMinor = baseBlock[0] & 0x0F
            let maxRateGbps = Double(baseBlock[1]) * 0.27
            let maxLanes = baseBlock[2] & 0x1F
            lines.append(String(format: "DPCD Revision: %d.%d | Max Link Rate: %.2f Gbps/lane | Max Lanes: %d", revMajor, revMinor, maxRateGbps, maxLanes))
            lines.append("Raw DPCD 0x00000..0x0000F:\n" + Self.formatHexDump(baseBlock, baseAddress: 0, omitZeroLines: false))
        } else {
            lines.append("Active Link Rate: \(linkInfo.linkRateMbps) Mbps/lane | Active Lanes: \(linkInfo.laneCount)")
        }
        return lines.joined(separator: "\n")
    }

    public func generateDSCReport(for display: DisplayDevice, dpcdTransport: DPCDTransport = LiveAppleSiliconDPCDTransport()) -> String {
        guard let dscCap = dpcdTransport.readDPCD(displayID: display.displayID, address: 0x00060, length: 16) else {
            return "DSC Report: DPCD AUX channel not exposed on \(display.name)."
        }
        let supported = (dscCap[0] & 0x01) != 0
        var lines = [
            "=== Display Stream Compression (DSC) Report: \(display.name) ===",
            "Sink DSC Capable (DPCD 0x00060): \(supported ? "YES" : "NO")"
        ]
        if supported, let pps = dpcdTransport.readDPCD(displayID: display.displayID, address: 0x00080, length: 128),
           let decoded = Self.decodeDSCPPS(pps), decoded.picWidth > 0 {
            lines.append("Active DSC Version: \(decoded.dscVersionMajor).\(decoded.dscVersionMinor)")
            lines.append(String(format: "Source BPC: %d | Compressed BPP: %.2f", decoded.bitsPerComponent, decoded.bitsPerPixel))
            lines.append("Picture Size: \(decoded.picWidth) × \(decoded.picHeight) | Slice Size: \(decoded.sliceWidth) × \(decoded.sliceHeight)")
            lines.append("Convert RGB: \(decoded.convertRGB) | Block Pred: \(decoded.blockPredEnable)")
        }
        return lines.joined(separator: "\n")
    }

    /// Soft-reset frozen Synaptics VMM7100 USB-C to HDMI 2.1 protocol converter via DPCD power cycle!
    public func resetVMM7100Adapter(for display: DisplayDevice, dpcdTransport: DPCDTransport = LiveAppleSiliconDPCDTransport()) -> Bool {
        // Set DPCD 0x00600 SET_POWER = 0x02 (D3 sleep), wait 60ms, then 0x01 (D0 normal operation)
        let sleepOK = dpcdTransport.writeDPCD(displayID: display.displayID, address: 0x00600, data: [0x02])
        usleep(60_000)
        let wakeOK = dpcdTransport.writeDPCD(displayID: display.displayID, address: 0x00600, data: [0x01])
        ConsoleLogger.shared.log(.info, category: "Diagnostics", "已向「\(display.name)」发送 DPCD 转换器软复位脉冲")
        return sleepOK && wakeOK
    }

    public static func formatHexDump(_ bytes: [UInt8], baseAddress: UInt32, omitZeroLines: Bool = true) -> String {
        var rows: [String] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(bytes.count, offset + 16)
            let slice = bytes[offset..<end]
            if omitZeroLines && slice.allSatisfy({ $0 == 0 }) {
                offset += 16
                continue
            }
            let hex = slice.map { String(format: "%02X", $0) }.joined(separator: " ")
            rows.append(String(format: "0x%05X: %@", baseAddress + UInt32(offset), hex))
            offset += 16
        }
        return rows.joined(separator: "\n")
    }
}
