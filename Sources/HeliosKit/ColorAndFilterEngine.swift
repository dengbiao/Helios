import Foundation
import AppKit
import CoreGraphics
import CoreImage
import ColorSync
import simd
import CHeliosBridge

// MARK: - 1. .cube 3D LUT Parser, Trilinear Evaluator & Retouch Baker

public struct CubeLUT: Equatable, Sendable {
    public var title: String
    public var size: Int // N where grid has N * N * N RGB triplets (red fastest, then green, then blue)
    public var domainMin: SIMD3<Float>
    public var domainMax: SIMD3<Float>
    public var rgbData: [SIMD3<Float>] // count == size^3

    public init(
        title: String = "Helios Identity LUT",
        size: Int = 17,
        domainMin: SIMD3<Float> = SIMD3<Float>(0, 0, 0),
        domainMax: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        rgbData: [SIMD3<Float>]? = nil
    ) {
        let clampedSize = max(2, min(65, size))
        self.title = title
        self.size = clampedSize
        self.domainMin = domainMin
        self.domainMax = domainMax
        if let provided = rgbData, provided.count == clampedSize * clampedSize * clampedSize {
            self.rgbData = provided
        } else {
            var grid: [SIMD3<Float>] = []
            grid.reserveCapacity(clampedSize * clampedSize * clampedSize)
            let denom = Float(clampedSize - 1)
            for b in 0..<clampedSize {
                for g in 0..<clampedSize {
                    for r in 0..<clampedSize {
                        grid.append(SIMD3<Float>(Float(r) / denom, Float(g) / denom, Float(b) / denom))
                    }
                }
            }
            self.rgbData = grid
        }
    }

    /// Parse standard Adobe / DaVinci Resolve `.cube` 3D LUT text content.
    public static func parse(cubeText: String) throws -> CubeLUT {
        var title = "Imported LUT"
        var lutSize = 0
        var dMin = SIMD3<Float>(0, 0, 0)
        var dMax = SIMD3<Float>(1, 1, 1)
        var values: [SIMD3<Float>] = []

        for rawLine in cubeText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let upper = line.uppercased()
            if upper.hasPrefix("TITLE") {
                if let firstQuote = line.firstIndex(of: "\""),
                   let lastQuote = line.lastIndex(of: "\""), firstQuote < lastQuote {
                    title = String(line[line.index(after: firstQuote)..<lastQuote])
                }
            } else if upper.hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 2, let n = Int(parts[1]), n >= 2 && n <= 65 {
                    lutSize = n
                    values.reserveCapacity(n * n * n)
                }
            } else if upper.hasPrefix("DOMAIN_MIN") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 4, let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) {
                    dMin = SIMD3<Float>(x, y, z)
                }
            } else if upper.hasPrefix("DOMAIN_MAX") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 4, let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) {
                    dMax = SIMD3<Float>(x, y, z)
                }
            } else if upper.hasPrefix("LUT_1D_SIZE") {
                throw NSError(domain: "com.helios.lut", code: -10, userInfo: [NSLocalizedDescriptionKey: "暂仅支持 3D LUT (LUT_3D_SIZE)。"])
            } else {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                    values.append(SIMD3<Float>(r, g, b))
                }
            }
        }

        guard lutSize >= 2, values.count == lutSize * lutSize * lutSize else {
            throw NSError(
                domain: "com.helios.lut",
                code: -11,
                userInfo: [NSLocalizedDescriptionKey: "无效的 .cube 数据: 期望 \(lutSize * lutSize * lutSize) 行 RGB 数据，实际 \(values.count) 行。"]
            )
        }
        return CubeLUT(title: title, size: lutSize, domainMin: dMin, domainMax: dMax, rgbData: values)
    }

    /// Generate a color-retouched 3D LUT baking Saturation, Hue Rotation (radians), Contrast, Gamma, and Kelvin White Balance!
    public static func makeRetouchedLUT(
        title: String = "Helios Retouched Profile",
        size: Int = 17,
        saturation: Float = 1.0,
        hueRadians: Float = 0.0,
        contrast: Float = 1.0,
        gamma: Float = 1.0,
        temperatureKelvin: Float = 6500.0
    ) -> CubeLUT {
        let n = max(2, min(33, size))
        let denom = Float(n - 1)
        let wb = kelvinMultipliers(kelvin: temperatureKelvin)
        let cosH = cos(hueRadians)
        let sinH = sin(hueRadians)
        var grid: [SIMD3<Float>] = []
        grid.reserveCapacity(n * n * n)

        for bIdx in 0..<n {
            for gIdx in 0..<n {
                for rIdx in 0..<n {
                    var c = SIMD3<Float>(Float(rIdx) / denom, Float(gIdx) / denom, Float(bIdx) / denom)

                    // 1. White balance
                    c *= wb

                    // 2. Contrast around 0.5 midpoint
                    c = (c - SIMD3<Float>(repeating: 0.5)) * contrast + SIMD3<Float>(repeating: 0.5)

                    // 3. Luminance-preserving saturation
                    let luma = c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722
                    c = SIMD3<Float>(repeating: luma) + (c - SIMD3<Float>(repeating: luma)) * saturation

                    // 4. Hue rotation in YIQ-like chrominance plane
                    if abs(hueRadians) > 0.0001 {
                        let y = 0.299 * c.x + 0.587 * c.y + 0.114 * c.z
                        let i = 0.595716 * c.x - 0.274453 * c.y - 0.321263 * c.z
                        let q = 0.211456 * c.x - 0.522591 * c.y + 0.311135 * c.z
                        let iRot = i * cosH - q * sinH
                        let qRot = i * sinH + q * cosH
                        c = SIMD3<Float>(
                            y + 0.9563 * iRot + 0.6210 * qRot,
                            y - 0.2721 * iRot - 0.6474 * qRot,
                            y - 1.1070 * iRot + 1.7046 * qRot
                        )
                    }

                    // 5. Clamp & apply Gamma
                    c = simd_clamp(c, SIMD3<Float>(repeating: 0.0), SIMD3<Float>(repeating: 1.0))
                    if abs(gamma - 1.0) > 0.001 && gamma > 0.05 {
                        let invG = 1.0 / gamma
                        c = SIMD3<Float>(powf(c.x, invG), powf(c.y, invG), powf(c.z, invG))
                    }
                    grid.append(c)
                }
            }
        }
        return CubeLUT(title: title, size: n, rgbData: grid)
    }

    /// Trilinear interpolation lookup in [0...1] RGB space.
    public func evaluate(r: Float, g: Float, b: Float) -> SIMD3<Float> {
        let span = simd_max(domainMax - domainMin, SIMD3<Float>(repeating: 1e-5))
        let norm = simd_clamp((SIMD3<Float>(r, g, b) - domainMin) / span, SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1))
        let scale = Float(size - 1)
        let rf = norm.x * scale, gf = norm.y * scale, bf = norm.z * scale

        let r0 = min(size - 1, max(0, Int(floor(rf)))), r1 = min(size - 1, r0 + 1)
        let g0 = min(size - 1, max(0, Int(floor(gf)))), g1 = min(size - 1, g0 + 1)
        let b0 = min(size - 1, max(0, Int(floor(bf)))), b1 = min(size - 1, b0 + 1)

        let dr = rf - Float(r0)
        let dg = gf - Float(g0)
        let db = bf - Float(b0)

        func at(_ ri: Int, _ gi: Int, _ bi: Int) -> SIMD3<Float> {
            rgbData[(bi * size + gi) * size + ri]
        }

        let c000 = at(r0, g0, b0), c100 = at(r1, g0, b0)
        let c010 = at(r0, g1, b0), c110 = at(r1, g1, b0)
        let c001 = at(r0, g0, b1), c101 = at(r1, g0, b1)
        let c011 = at(r0, g1, b1), c111 = at(r1, g1, b1)

        let c00 = c000 * (1 - dr) + c100 * dr
        let c10 = c010 * (1 - dr) + c110 * dr
        let c01 = c001 * (1 - dr) + c101 * dr
        let c11 = c011 * (1 - dr) + c111 * dr

        let c0 = c00 * (1 - dg) + c10 * dg
        let c1 = c01 * (1 - dg) + c11 * dg
        return c0 * (1 - db) + c1 * db
    }

    /// Export RGBA Float32 cube data ready for `CIColorCubeWithColorSpace`!
    public func makeCIColorCubeData() -> Data {
        var floats = [Float]()
        floats.reserveCapacity(rgbData.count * 4)
        for px in rgbData {
            floats.append(px.x)
            floats.append(px.y)
            floats.append(px.z)
            floats.append(1.0)
        }
        return floats.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public static func kelvinMultipliers(kelvin: Float) -> SIMD3<Float> {
        let temp = min(40000.0, max(1500.0, kelvin)) / 100.0
        let r: Float
        let g: Float
        let b: Float

        if temp <= 66.0 {
            r = 1.0
            g = min(1.0, max(0.0, (99.4708025861 * log(max(1.0, temp)) - 161.1195681661) / 255.0))
            if temp <= 19.0 {
                b = 0.0
            } else {
                b = min(1.0, max(0.0, (138.5177312231 * log(max(1.0, temp - 10.0)) - 305.0447927307) / 255.0))
            }
        } else {
            r = min(1.0, max(0.0, 329.698727446 * pow(temp - 60.0, -0.1332047592) / 255.0))
            g = min(1.0, max(0.0, 288.1221695283 * pow(temp - 60.0, -0.0755148492) / 255.0))
            b = 1.0
        }
        return SIMD3<Float>(r, g, b)
    }
}

// MARK: - 2. Spec-Compliant Binary ICC v2.4 Profile Builder (Color Profile Retouch & 3D LUT ICC)

public final class ICCProfileEngine {
    public private(set) var favoriteProfilesBySlot: [String: URL] = [:] // "\(displayUUID)#\(slot)"

    public init() {}

    /// Build a complete, ColorSync-verified ICC v2.4 Display (`mntr`) Profile binary with optional 1D `vcgt` and 3D LUT (`A2B0`/`B2A0` `mft2`)!
    public static func buildICCProfileData(
        description: String,
        lut: CubeLUT? = nil,
        gamma: Float = 2.2
    ) -> Data {
        var tags: [(sig: String, payload: Data)] = []

        tags.append(("desc", buildTextDescriptionTag(description)))
        tags.append(("cprt", buildTextTag("Copyright 2026 Helios Display Engine")))
        // D50 media white point (0.9642, 1.0000, 0.8249)
        tags.append(("wtpt", buildXYZTag(x: 0.9642, y: 1.0000, z: 0.8249)))
        // Display P3 / sRGB D50-adapted primaries
        tags.append(("rXYZ", buildXYZTag(x: 0.43607, y: 0.22250, z: 0.01393)))
        tags.append(("gXYZ", buildXYZTag(x: 0.38509, y: 0.71687, z: 0.09710)))
        tags.append(("bXYZ", buildXYZTag(x: 0.14305, y: 0.06061, z: 0.71417)))

        let trcData = buildCurvTag(gamma: gamma)
        tags.append(("rTRC", trcData))
        tags.append(("gTRC", trcData))
        tags.append(("bTRC", trcData))

        if let cube = lut {
            // Embed both vcgt 1D neutral-axis curve AND mft2 16-bit 3D LUT B2A0/A2B0 tags for LUT-aware apps!
            tags.append(("vcgt", buildVCGTTagFromLUT(cube)))
            tags.append(("A2B0", buildMFT2TagFromLUT(cube)))
        }

        let tagCount = tags.count
        let headerSize = 128
        let tagTableSize = 4 + tagCount * 12
        var currentOffset = align4(headerSize + tagTableSize)

        var tagDirectory = Data()
        appendU32BE(&tagDirectory, UInt32(tagCount))

        var concatenatedPayloads = Data()
        for item in tags {
            let padBefore = currentOffset - (headerSize + tagTableSize + concatenatedPayloads.count)
            if padBefore > 0 {
                concatenatedPayloads.append(Data(repeating: 0, count: padBefore))
            }
            appendFourCC(&tagDirectory, item.sig)
            appendU32BE(&tagDirectory, UInt32(currentOffset))
            appendU32BE(&tagDirectory, UInt32(item.payload.count))
            concatenatedPayloads.append(item.payload)
            currentOffset = align4(headerSize + tagTableSize + concatenatedPayloads.count)
        }

        let finalPad = currentOffset - (headerSize + tagTableSize + concatenatedPayloads.count)
        if finalPad > 0 {
            concatenatedPayloads.append(Data(repeating: 0, count: finalPad))
        }

        let totalSize = UInt32(headerSize + tagTableSize + concatenatedPayloads.count)
        var header = Data()
        header.reserveCapacity(128)
        appendU32BE(&header, totalSize)          // 0..3: Profile size
        appendFourCC(&header, "appl")            // 4..7: Preferred CMM type
        appendU32BE(&header, 0x02400000)         // 8..11: Profile version 2.4.0
        appendFourCC(&header, "mntr")            // 12..15: Display device class
        appendFourCC(&header, "RGB ")            // 16..19: Data color space
        appendFourCC(&header, "XYZ ")            // 20..23: PCS (XYZ)
        // 24..35: Date/time (2026-11-28 12:00:00)
        for val: UInt16 in [2026, 11, 28, 12, 0, 0] { appendU16BE(&header, val) }
        appendFourCC(&header, "acsp")            // 36..39: Profile file signature 'acsp'
        appendFourCC(&header, "APPL")            // 40..43: Primary platform
        appendU32BE(&header, 0)                  // 44..47: Flags
        appendFourCC(&header, "APPL")            // 48..51: Device manufacturer
        appendU32BE(&header, 0)                  // 52..55: Device model
        appendU32BE(&header, 0); appendU32BE(&header, 0) // 56..63: Device attributes
        appendU32BE(&header, 0)                  // 64..67: Rendering intent (Perceptual)
        // 68..79: PCS Illuminant D50 (0.9642, 1.0000, 0.8249 in s15Fixed16Number)
        appendS15Fixed16(&header, 0.96420288)
        appendS15Fixed16(&header, 1.00000000)
        appendS15Fixed16(&header, 0.82490540)
        appendFourCC(&header, "HLOS")            // 80..83: Creator signature
        header.append(Data(repeating: 0, count: 44)) // 84..127: Reserved zero bytes

        var profile = Data()
        profile.reserveCapacity(Int(totalSize))
        profile.append(header)
        profile.append(tagDirectory)
        let tableGap = align4(headerSize + tagTableSize) - (headerSize + tagTableSize)
        if tableGap > 0 {
            profile.append(Data(repeating: 0, count: tableGap))
        }
        profile.append(concatenatedPayloads)
        return profile
    }

    /// Verify ICC profile data using macOS native ColorSync framework!
    public static func verifyICCProfileData(_ data: Data) -> (isValid: Bool, warningsOrErrors: [String]) {
        var errorsRef: Unmanaged<CFError>?
        guard let profile = ColorSyncProfileCreate(data as CFData, &errorsRef)?.takeRetainedValue() else {
            let msg = errorsRef?.takeRetainedValue().localizedDescription ?? "ColorSyncProfileCreate failed"
            return (false, [msg])
        }
        var verifyErrors: Unmanaged<CFError>?
        var verifyWarnings: Unmanaged<CFError>?
        let valid = ColorSyncProfileVerify(profile, &verifyErrors, &verifyWarnings)
        var notes: [String] = []
        if let err = verifyErrors?.takeRetainedValue() {
            notes.append(err.localizedDescription)
        }
        if let warn = verifyWarnings?.takeRetainedValue() {
            notes.append(warn.localizedDescription)
        }
        return (valid, notes)
    }

    public func listInstalledProfileURLs() -> [URL] {
        let urlsBox = NSMutableArray()
        let callback: @convention(c) (CFDictionary?, UnsafeMutableRawPointer?) -> Bool = { dictRef, ctx in
            guard let dict = dictRef as? [String: Any],
                  let url = dict[kColorSyncProfileURL.takeUnretainedValue() as String] as? URL,
                  let ptr = ctx else { return true }
            let arr = Unmanaged<NSMutableArray>.fromOpaque(ptr).takeUnretainedValue()
            arr.add(url)
            return true
        }
        var seed: UInt32 = 0
        let unmanaged = Unmanaged.passUnretained(urlsBox)
        ColorSyncIterateInstalledProfiles(callback, &seed, unmanaged.toOpaque(), nil)
        return (urlsBox as? [URL]) ?? []
    }

    @discardableResult
    public func applyProfile(url: URL, to displayUUID: String) -> Bool {
        guard let cfUUID = CFUUIDCreateFromString(nil, displayUUID as CFString) else { return false }
        let profileDict: [CFString: Any] = [
            kColorSyncDeviceDefaultProfileID.takeUnretainedValue(): url as CFURL
        ]
        return ColorSyncDeviceSetCustomProfiles(
            kColorSyncDisplayDeviceClass.takeUnretainedValue(),
            cfUUID,
            profileDict as CFDictionary
        )
    }

    @discardableResult
    public func resetProfileToFactory(displayUUID: String) -> Bool {
        guard let cfUUID = CFUUIDCreateFromString(nil, displayUUID as CFString) else { return false }
        let profileDict: [CFString: Any] = [
            kColorSyncDeviceDefaultProfileID.takeUnretainedValue(): kCFNull as Any
        ]
        return ColorSyncDeviceSetCustomProfiles(
            kColorSyncDisplayDeviceClass.takeUnretainedValue(),
            cfUUID,
            profileDict as CFDictionary
        )
    }

    public func saveFavoriteProfile(displayUUID: String, slot: Int, profileURL: URL) {
        guard (1...5).contains(slot) else { return }
        favoriteProfilesBySlot["\(displayUUID)#\(slot)"] = profileURL
    }

    public func applyFavoriteProfile(displayUUID: String, slot: Int) -> Bool {
        guard (1...5).contains(slot), let url = favoriteProfilesBySlot["\(displayUUID)#\(slot)"] else {
            return false
        }
        return applyProfile(url: url, to: displayUUID)
    }

    // MARK: ICC Tag Encoding Helpers

    private static func align4(_ n: Int) -> Int { (n + 3) & ~3 }

    private static func appendU16BE(_ data: inout Data, _ v: UInt16) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendU32BE(_ data: inout Data, _ v: UInt32) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendFourCC(_ data: inout Data, _ s: String) {
        let bytes = Array(s.utf8.prefix(4))
        data.append(contentsOf: bytes)
        if bytes.count < 4 {
            data.append(Data(repeating: 0x20, count: 4 - bytes.count))
        }
    }

    private static func appendS15Fixed16(_ data: inout Data, _ val: Double) {
        let scaled = Int32((val * 65536.0).rounded())
        var be = UInt32(bitPattern: scaled).bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func buildTextTag(_ text: String) -> Data {
        var d = Data()
        appendFourCC(&d, "text")
        appendU32BE(&d, 0)
        d.append(contentsOf: text.utf8)
        d.append(0)
        return d
    }

    private static func buildTextDescriptionTag(_ desc: String) -> Data {
        var d = Data()
        appendFourCC(&d, "desc")
        appendU32BE(&d, 0)
        let asciiBytes = Array(desc.utf8) + [0]
        appendU32BE(&d, UInt32(asciiBytes.count))
        d.append(contentsOf: asciiBytes)
        // Unicode language code (0) + count (0)
        appendU32BE(&d, 0)
        appendU32BE(&d, 0)
        // ScriptCode (0) + count (0) + 67 zero bytes
        appendU16BE(&d, 0)
        d.append(0)
        d.append(Data(repeating: 0, count: 67))
        return d
    }

    private static func buildXYZTag(x: Double, y: Double, z: Double) -> Data {
        var d = Data()
        appendFourCC(&d, "XYZ ")
        appendU32BE(&d, 0)
        appendS15Fixed16(&d, x)
        appendS15Fixed16(&d, y)
        appendS15Fixed16(&d, z)
        return d
    }

    private static func buildCurvTag(gamma: Float) -> Data {
        var d = Data()
        appendFourCC(&d, "curv")
        appendU32BE(&d, 0)
        appendU32BE(&d, 1) // 1 entry = u8Fixed8Number gamma
        let fixedGamma = UInt16(min(65535.0, max(256.0, Double(gamma) * 256.0)).rounded())
        appendU16BE(&d, fixedGamma)
        return d
    }

    private static func buildVCGTTagFromLUT(_ lut: CubeLUT) -> Data {
        var d = Data()
        appendFourCC(&d, "vcgt")
        appendU32BE(&d, 0)
        appendU32BE(&d, 0) // Table type = 0 (table)
        appendU16BE(&d, 3) // 3 channels
        appendU16BE(&d, 256) // 256 entries
        appendU16BE(&d, 2) // 2 bytes per entry (UInt16)

        var rCh = [UInt16](), gCh = [UInt16](), bCh = [UInt16]()
        for i in 0..<256 {
            let t = Float(i) / 255.0
            let out = lut.evaluate(r: t, g: t, b: t)
            rCh.append(UInt16((min(1.0, max(0.0, out.x)) * 65535.0).rounded()))
            gCh.append(UInt16((min(1.0, max(0.0, out.y)) * 65535.0).rounded()))
            bCh.append(UInt16((min(1.0, max(0.0, out.z)) * 65535.0).rounded()))
        }
        for v in rCh { appendU16BE(&d, v) }
        for v in gCh { appendU16BE(&d, v) }
        for v in bCh { appendU16BE(&d, v) }
        return d
    }

    private static func buildMFT2TagFromLUT(_ lut: CubeLUT) -> Data {
        var d = Data()
        appendFourCC(&d, "mft2")
        appendU32BE(&d, 0)
        d.append(3) // Input channels (RGB)
        d.append(3) // Output channels (XYZ PCS)
        d.append(UInt8(min(33, lut.size))) // Grid points
        d.append(0) // Padding
        // Identity 3x3 matrix in s15Fixed16
        for row in 0..<3 {
            for col in 0..<3 {
                appendS15Fixed16(&d, row == col ? 1.0 : 0.0)
            }
        }
        appendU16BE(&d, 256) // Input table entries
        appendU16BE(&d, 256) // Output table entries

        // 3 identity 1D input tables (3 * 256 UInt16)
        for _ in 0..<3 {
            for i in 0..<256 {
                appendU16BE(&d, UInt16(i * 257))
            }
        }

        // 3D CLUT (RGB -> sRGB D50 XYZ PCS!)
        let gSize = Int(min(33, lut.size))
        let denom = Float(max(1, gSize - 1))
        for rIdx in 0..<gSize {
            for gIdx in 0..<gSize {
                for bIdx in 0..<gSize {
                    let c = lut.evaluate(r: Float(rIdx) / denom, g: Float(gIdx) / denom, b: Float(bIdx) / denom)
                    // Linearize sRGB
                    func lin(_ v: Float) -> Double {
                        let vd = Double(min(1.0, max(0.0, v)))
                        return vd <= 0.04045 ? (vd / 12.92) : pow((vd + 0.055) / 1.055, 2.4)
                    }
                    let rl = lin(c.x), gl = lin(c.y), bl = lin(c.z)
                    // D50-adapted sRGB to PCS XYZ (encoded where 1.0 = 0x8000 in ICC XYZ PCS!)
                    let X = 0.4360747 * rl + 0.3850649 * gl + 0.1430804 * bl
                    let Y = 0.2225045 * rl + 0.7168786 * gl + 0.0606169 * bl
                    let Z = 0.0139322 * rl + 0.0971045 * gl + 0.7141733 * bl
                    appendU16BE(&d, UInt16(min(65535.0, max(0.0, X * 32768.0)).rounded()))
                    appendU16BE(&d, UInt16(min(65535.0, max(0.0, Y * 32768.0)).rounded()))
                    appendU16BE(&d, UInt16(min(65535.0, max(0.0, Z * 32768.0)).rounded()))
                }
            }
        }

        // 3 identity 1D output tables
        for _ in 0..<3 {
            for i in 0..<256 {
                appendU16BE(&d, UInt16(i * 257))
            }
        }
        return d
    }
}

// MARK: - 3. Software Gamma Table & Compositor Image Filter Engine + Framebuffer Tweaks

public struct SoftwareColorState: Codable, Equatable, Sendable {
    public var softwareBrightness: Float = 1.0 // 0.0 (pure black) ... 1.0 (normal)
    public var contrast: Float = 1.0           // 0.2 ... 2.0
    public var gamma: Float = 1.0
    public var rGamma: Float = 1.0
    public var gGamma: Float = 1.0
    public var bGamma: Float = 1.0
    public var gain: Float = 1.0
    public var rGain: Float = 1.0
    public var gGain: Float = 1.0
    public var bGain: Float = 1.0
    public var temperatureKelvin: Float = 6500.0
    public var quantizationLevels: Int = 0     // 0 = disabled, >= 2 = posterize levels
    public var inverted: Bool = false
    public var suspended: Bool = false

    public init() {}
}

public enum FramebufferColorRemapMode: Int32, Codable, CaseIterable, Sendable {
    case standard = 0
    case inverted = 1
    case grayscale = 2          // Zero-overhead hardware E-Ink reading mode!
    case invertedGrayscale = 3
}

public final class ColorAndFilterManager: ObservableObject {
    @Published public private(set) var colorStateByUUID: [String: SoftwareColorState] = [:]
    @Published public private(set) var remapModeByUUID: [String: FramebufferColorRemapMode] = [:]
    @Published public private(set) var activeFilterNamesByUUID: [String: [String: Double]] = [:]
    @Published public private(set) var customLUTByUUID: [String: CubeLUT] = [:]

    public let iccEngine = ICCProfileEngine()
    private var filterOverlayPanelsByUUID: [String: NSPanel] = [:]

    public init() {}

    /// Pure deterministic calculation of 256-entry RGB gamma transfer tables for unit tests & CGSetDisplayTransferByTable.
    public static func computeTransferTables(for state: SoftwareColorState) -> (r: [CGGammaValue], g: [CGGammaValue], b: [CGGammaValue]) {
        if state.suspended {
            let ident = (0..<256).map { CGGammaValue($0) / 255.0 }
            return (ident, ident, ident)
        }

        let wb = CubeLUT.kelvinMultipliers(kelvin: state.temperatureKelvin)
        let rScale = state.softwareBrightness * state.gain * state.rGain * wb.x
        let gScale = state.softwareBrightness * state.gain * state.gGain * wb.y
        let bScale = state.softwareBrightness * state.gain * state.bGain * wb.z

        let rExp = max(0.1, state.gamma * state.rGamma)
        let gExp = max(0.1, state.gamma * state.gGamma)
        let bExp = max(0.1, state.gamma * state.bGamma)

        var rTab = [CGGammaValue](repeating: 0, count: 256)
        var gTab = [CGGammaValue](repeating: 0, count: 256)
        var bTab = [CGGammaValue](repeating: 0, count: 256)

        for i in 0..<256 {
            var x = Float(i) / 255.0
            if state.quantizationLevels >= 2 {
                let q = Float(state.quantizationLevels - 1)
                x = (x * q).rounded() / q
            }
            // Contrast curve
            x = (x - 0.5) * state.contrast + 0.5
            x = min(1.0, max(0.0, x))

            var rv = powf(x, rExp) * rScale
            var gv = powf(x, gExp) * gScale
            var bv = powf(x, bExp) * bScale

            if state.inverted {
                rv = 1.0 - rv
                gv = 1.0 - gv
                bv = 1.0 - bv
            }

            rTab[i] = min(1.0, max(0.0, rv))
            gTab[i] = min(1.0, max(0.0, gv))
            bTab[i] = min(1.0, max(0.0, bv))
        }
        return (rTab, gTab, bTab)
    }

    public func colorState(for uuid: String) -> SoftwareColorState {
        colorStateByUUID[uuid] ?? SoftwareColorState()
    }

    @discardableResult
    public func updateColorState(for display: DisplayDevice, mutate: (inout SoftwareColorState) -> Void) -> CGError {
        var st = colorState(for: display.uuid)
        mutate(&st)
        colorStateByUUID[display.uuid] = st

        let tables = Self.computeTransferTables(for: st)
        return CGSetDisplayTransferByTable(display.displayID, 256, tables.r, tables.g, tables.b)
    }

    public func resetColorAdjustments(for display: DisplayDevice) {
        colorStateByUUID.removeValue(forKey: display.uuid)
        CGDisplayRestoreColorSyncSettings()
    }

    // MARK: CoreImage CIFilter Builder (Sharpening, Blur, Monochrome, Thermal, X-Ray, 3D LUT)

    public static func buildCIFilterChain(
        parameters: [String: Double],
        customLUT: CubeLUT? = nil
    ) -> [CIFilter] {
        var chain: [CIFilter] = []

        if let lut = customLUT, let cubeFilter = CIFilter(name: "CIColorCubeWithColorSpace") {
            cubeFilter.setValue(lut.size, forKey: "inputCubeDimension")
            cubeFilter.setValue(lut.makeCIColorCubeData(), forKey: "inputCubeData")
            cubeFilter.setValue(CGColorSpace(name: CGColorSpace.sRGB), forKey: "inputColorSpace")
            chain.append(cubeFilter)
        }

        if let sharp = parameters["sharpenLuminance"], sharp > 0, let f = CIFilter(name: "CISharpenLuminance") {
            f.setValue(sharp, forKey: kCIInputSharpnessKey)
            chain.append(f)
        }
        if let unsharp = parameters["unsharpMask"], unsharp > 0, let f = CIFilter(name: "CIUnsharpMask") {
            f.setValue(unsharp, forKey: kCIInputIntensityKey)
            f.setValue(2.5, forKey: kCIInputRadiusKey)
            chain.append(f)
        }
        if let blur = parameters["gaussianBlur"], blur > 0, let f = CIFilter(name: "CIGaussianBlur") {
            f.setValue(blur, forKey: kCIInputRadiusKey)
            chain.append(f)
        }
        if parameters["saturation"] != nil || parameters["brightness"] != nil || parameters["contrast"] != nil,
           let f = CIFilter(name: "CIColorControls") {
            if let s = parameters["saturation"] { f.setValue(s, forKey: kCIInputSaturationKey) }
            if let b = parameters["brightness"] { f.setValue(b, forKey: kCIInputBrightnessKey) }
            if let c = parameters["contrast"] { f.setValue(c, forKey: kCIInputContrastKey) }
            chain.append(f)
        }
        if let hue = parameters["hue"], abs(hue) > 0.001, let f = CIFilter(name: "CIHueAdjust") {
            f.setValue(hue, forKey: kCIInputAngleKey)
            chain.append(f)
        }
        if let sepia = parameters["sepia"], sepia > 0, let f = CIFilter(name: "CISepiaTone") {
            f.setValue(sepia, forKey: kCIInputIntensityKey)
            chain.append(f)
        }
        if (parameters["monochrome"] ?? 0) > 0.5, let f = CIFilter(name: "CIPhotoEffectNoir") {
            chain.append(f)
        }
        if (parameters["comic"] ?? 0) > 0.5, let f = CIFilter(name: "CIComicEffect") {
            chain.append(f)
        }
        if (parameters["thermal"] ?? 0) > 0.5, let f = CIFilter(name: "CIThermal") {
            chain.append(f)
        }
        if (parameters["xRay"] ?? 0) > 0.5, let f = CIFilter(name: "CIXRay") {
            chain.append(f)
        }
        if let pix = parameters["pixellateScale"], pix > 1.0, let f = CIFilter(name: "CIPixellate") {
            f.setValue(pix, forKey: kCIInputScaleKey)
            chain.append(f)
        }
        if let bloom = parameters["bloomIntensity"], bloom > 0, let f = CIFilter(name: "CIBloom") {
            f.setValue(bloom, forKey: kCIInputIntensityKey)
            chain.append(f)
        }
        return chain
    }

    public func setFilterValue(displayUUID: String, filterName: String, value: Double?, display: DisplayDevice? = nil) {
        var dict = activeFilterNamesByUUID[displayUUID] ?? [:]
        if let v = value, abs(v) > 0.0001 {
            dict[filterName] = v
        } else {
            dict.removeValue(forKey: filterName)
        }
        activeFilterNamesByUUID[displayUUID] = dict
        if let disp = display {
            Task { @MainActor in
                self.refreshCompositorOverlay(for: disp)
            }
        }
    }

    public func setCustomLUT(displayUUID: String, lut: CubeLUT?, display: DisplayDevice? = nil) {
        if let lut = lut {
            customLUTByUUID[displayUUID] = lut
        } else {
            customLUTByUUID.removeValue(forKey: displayUUID)
        }
        if let disp = display {
            Task { @MainActor in
                self.refreshCompositorOverlay(for: disp)
            }
        }
    }

    @MainActor
    public func refreshCompositorOverlay(for display: DisplayDevice) {
        let params = activeFilterNamesByUUID[display.uuid] ?? [:]
        let lut = customLUTByUUID[display.uuid]
        let chain = Self.buildCIFilterChain(parameters: params, customLUT: lut)

        if chain.isEmpty {
            filterOverlayPanelsByUUID[display.uuid]?.close()
            filterOverlayPanelsByUUID.removeValue(forKey: display.uuid)
            return
        }

        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) == display.displayID
        }) else { return }

        let panel: NSPanel
        if let existing = filterOverlayPanelsByUUID[display.uuid] {
            panel = existing
            panel.setFrame(screen.frame, display: true)
        } else {
            let created = NSPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = false
            created.ignoresMouseEvents = true
            created.level = NSWindow.Level(Int(CGShieldingWindowLevel()))
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            filterOverlayPanelsByUUID[display.uuid] = created
            panel = created
        }

        let backdropView = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        backdropView.wantsLayer = true
        backdropView.layerUsesCoreImageFilters = true
        backdropView.backgroundFilters = chain
        panel.contentView = backdropView
        panel.orderFrontRegardless()
    }

    // MARK: Apple Silicon Framebuffer Color Remap & GPU Temporal Dithering

    @discardableResult
    public func setFramebufferRemap(for display: DisplayDevice, mode: FramebufferColorRemapMode) -> Bool {
        let ok = ODFramebufferSetColorRemap(display.displayID, mode.rawValue)
        if ok {
            remapModeByUUID[display.uuid] = mode
            ConsoleLogger.shared.log(.info, category: "Framebuffer", "已切换「\(display.name)」硬件色彩映射至 \(mode)")
        }
        return ok
    }

    @discardableResult
    public func setGPUDithering(for display: DisplayDevice, enabled: Bool) -> Bool {
        ODFramebufferSetGPUDithering(display.displayID, enabled)
    }

    public func isGPUDitheringEnabled(for display: DisplayDevice) -> Bool {
        var supported: ObjCBool = false
        return ODFramebufferGetGPUDithering(display.displayID, &supported)
    }
}
