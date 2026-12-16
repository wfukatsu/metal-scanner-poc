import Foundation

// MARK: - Phase 1: Bayer RAW Linearization & Linear Flash Subtraction (Issue #1)

public enum BayerPattern: String, Codable, Equatable, Sendable {
    case rggb
    case bggr
    case grbg
    case gbrg
}

public enum IlluminationMode: String, Codable, Equatable, Sendable, CaseIterable {
    case trueToneFlash = "true_tone_flash"
    case torchPulse = "torch_pulse"
    case ambientOnly = "ambient_only"

    public var displayNameJa: String {
        switch self {
        case .trueToneFlash: return "True Tone フラッシュ"
        case .torchPulse: return "固定出力 Torch パルス"
        case .ambientOnly: return "通常光のみ"
        }
    }
}

public enum RawRadiometricError: LocalizedError, Equatable, Sendable {
    case invalidDimensions(width: Int, height: Int)
    case invalidSampleCount(expected: Int, actual: Int)
    case invalidBlackOrWhiteLevel
    case noValidPixels
    case invalidExposureScale

    public var errorDescription: String? {
        switch self {
        case .invalidDimensions(let w, let h):
            return "無効なRAW画像サイズです (\(w)x\(h))。Bayer配列は2以上の偶数サイズが必要です。"
        case .invalidSampleCount(let expected, let actual):
            return "RAWサンプル数が一致しません（期待: \(expected), 実際: \(actual)）。"
        case .invalidBlackOrWhiteLevel:
            return "DNGのBlackLevel / WhiteLevel設定が無効です（WhiteLevel > BlackLevel が必要です）。"
        case .noValidPixels:
            return "飽和画素を除く有効な線形画素が存在しません。"
        case .invalidExposureScale:
            return "露光時間およびISO感度は正の値である必要があります。"
        }
    }
}

/// Camera and DNG radiometric exposure metadata captured alongside each frame.
public struct RawExposureMetadata: Codable, Equatable, Sendable {
    public let exposureDurationSeconds: Double
    public let iso: Double
    public let lensPosition: Double?
    public let whiteBalanceGains: [Double]?
    public let blackLevel: [Double]
    public let whiteLevel: Double
    public let illuminationMode: IlluminationMode
    public let isBayerRAW: Bool
    /// Optional 3x3 row-major DNG ForwardMatrix (Camera RGB -> CIE XYZ D50).
    public let forwardMatrix1: [Double]?
    /// Optional 3x3 row-major DNG ColorMatrix (CIE XYZ -> Camera RGB).
    public let colorMatrix1: [Double]?
    /// Optional DNG AsShotNeutral 3-vector.
    public let asShotNeutral: [Double]?

    /// Exposure product `t * ISO`, proportional to linear sensor sensitivity scale.
    public var exposureScale: Double? {
        guard exposureDurationSeconds.isFinite, iso.isFinite,
              exposureDurationSeconds > 0, iso > 0 else {
            return nil
        }
        return exposureDurationSeconds * iso
    }

    public init(
        exposureDurationSeconds: Double,
        iso: Double,
        lensPosition: Double? = nil,
        whiteBalanceGains: [Double]? = nil,
        blackLevel: [Double] = [0.0, 0.0, 0.0, 0.0],
        whiteLevel: Double = 16383.0,
        illuminationMode: IlluminationMode = .ambientOnly,
        isBayerRAW: Bool = true,
        forwardMatrix1: [Double]? = nil,
        colorMatrix1: [Double]? = nil,
        asShotNeutral: [Double]? = nil
    ) {
        self.exposureDurationSeconds = exposureDurationSeconds
        self.iso = iso
        self.lensPosition = lensPosition
        self.whiteBalanceGains = whiteBalanceGains
        self.blackLevel = blackLevel
        self.whiteLevel = whiteLevel
        self.illuminationMode = illuminationMode
        self.isBayerRAW = isBayerRAW
        self.forwardMatrix1 = forwardMatrix1
        self.colorMatrix1 = colorMatrix1
        self.asShotNeutral = asShotNeutral
    }

    enum CodingKeys: String, CodingKey {
        case exposureDurationSeconds = "exposure_duration_seconds"
        case iso
        case lensPosition = "lens_position"
        case whiteBalanceGains = "white_balance_gains"
        case blackLevel = "black_level"
        case whiteLevel = "white_level"
        case illuminationMode = "illumination_mode"
        case isBayerRAW = "is_bayer_raw"
        case forwardMatrix1 = "forward_matrix_1"
        case colorMatrix1 = "color_matrix_1"
        case asShotNeutral = "as_shot_neutral"
    }
}

/// Raw 12/14/16-bit Bayer CFA mosaic buffer prior to demosaicking.
public struct BayerRawBuffer: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let pattern: BayerPattern
    public let samples: [UInt16]
    /// Black level per 2x2 CFA quad position `[topLeft, topRight, bottomLeft, bottomRight]`.
    public let blackLevel: [Double]
    public let whiteLevel: Double
    /// Fraction of whiteLevel at or above which a raw sample is treated as saturated.
    public let saturationFraction: Double

    public init(
        width: Int,
        height: Int,
        pattern: BayerPattern = .rggb,
        samples: [UInt16],
        blackLevel: [Double] = [512, 512, 512, 512],
        whiteLevel: Double = 16383.0,
        saturationFraction: Double = 0.98
    ) throws {
        guard width >= 2, height >= 2, width % 2 == 0, height % 2 == 0 else {
            throw RawRadiometricError.invalidDimensions(width: width, height: height)
        }
        let expected = width * height
        guard samples.count == expected else {
            throw RawRadiometricError.invalidSampleCount(expected: expected, actual: samples.count)
        }
        let normalizedBL: [Double]
        if blackLevel.count == 4 {
            normalizedBL = blackLevel
        } else if let first = blackLevel.first {
            normalizedBL = [first, first, first, first]
        } else {
            normalizedBL = [0, 0, 0, 0]
        }
        guard whiteLevel.isFinite, normalizedBL.allSatisfy({ $0.isFinite && whiteLevel > $0 }) else {
            throw RawRadiometricError.invalidBlackOrWhiteLevel
        }

        self.width = width
        self.height = height
        self.pattern = pattern
        self.samples = samples
        self.blackLevel = normalizedBL
        self.whiteLevel = whiteLevel
        self.saturationFraction = min(1.0, max(0.5, saturationFraction))
    }

    /// Generates a synthetic uniform Bayer buffer from target linear `(r, g, b)` values in `[0, 1]`.
    public static func uniform(
        width: Int = 16,
        height: Int = 16,
        pattern: BayerPattern = .rggb,
        linearR: Double,
        linearG: Double,
        linearB: Double,
        blackLevel: Double = 512.0,
        whiteLevel: Double = 16383.0
    ) throws -> BayerRawBuffer {
        guard width >= 2, height >= 2, width % 2 == 0, height % 2 == 0 else {
            throw RawRadiometricError.invalidDimensions(width: width, height: height)
        }
        let span = whiteLevel - blackLevel
        func quantize(_ linear: Double) -> UInt16 {
            let val = (blackLevel + linear * span).rounded()
            return UInt16(min(65535.0, max(0.0, val)))
        }
        let rVal = quantize(linearR)
        let gVal = quantize(linearG)
        let bVal = quantize(linearB)

        let quad: (UInt16, UInt16, UInt16, UInt16)
        switch pattern {
        case .rggb: quad = (rVal, gVal, gVal, bVal)
        case .bggr: quad = (bVal, gVal, gVal, rVal)
        case .grbg: quad = (gVal, rVal, bVal, gVal)
        case .gbrg: quad = (gVal, bVal, rVal, gVal)
        }

        var samples = [UInt16](repeating: 0, count: width * height)
        for y in stride(from: 0, to: height, by: 2) {
            let row0 = y * width
            let row1 = (y + 1) * width
            for x in stride(from: 0, to: width, by: 2) {
                samples[row0 + x] = quad.0
                samples[row0 + x + 1] = quad.1
                samples[row1 + x] = quad.2
                samples[row1 + x + 1] = quad.3
            }
        }
        return try BayerRawBuffer(
            width: width,
            height: height,
            pattern: pattern,
            samples: samples,
            blackLevel: [blackLevel, blackLevel, blackLevel, blackLevel],
            whiteLevel: whiteLevel
        )
    }
}

/// A single scene-referred linear RGB sample with explicit saturation tracking.
public struct LinearRGBPixel: Equatable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let isSaturated: Bool

    public init(r: Double, g: Double, b: Double, isSaturated: Bool = false) {
        self.r = r
        self.g = g
        self.b = b
        self.isSaturated = isSaturated
    }

    /// Linear Rec. 709 luminance proxy (valid in linear light space).
    public var linearLuminance: Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}

/// Scene-referred floating-point linear RGB image buffer (no gamma, no local tone mapping).
public struct LinearRGBImageBuffer: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [LinearRGBPixel]

    public init(width: Int, height: Int, pixels: [LinearRGBPixel]) throws {
        guard width > 0, height > 0 else {
            throw RawRadiometricError.invalidDimensions(width: width, height: height)
        }
        let expected = width * height
        guard pixels.count == expected else {
            throw RawRadiometricError.invalidSampleCount(expected: expected, actual: pixels.count)
        }
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public static func solid(
        width: Int = 8,
        height: Int = 8,
        r: Double,
        g: Double,
        b: Double,
        isSaturated: Bool = false
    ) throws -> LinearRGBImageBuffer {
        let px = LinearRGBPixel(r: r, g: g, b: b, isSaturated: isSaturated)
        return try LinearRGBImageBuffer(
            width: width,
            height: height,
            pixels: Array(repeating: px, count: width * height)
        )
    }

    /// Creates a `LinearRGBImageBuffer` from an interleaved 32-bit float RGBA buffer
    /// (such as Core Image `.RGBAf` output in `extendedLinearSRGB`).
    public static func fromLinearRGBAFloat(
        width: Int,
        height: Int,
        floats: [Float],
        saturationThreshold: Float = 0.98
    ) throws -> LinearRGBImageBuffer {
        guard width > 0, height > 0 else {
            throw RawRadiometricError.invalidDimensions(width: width, height: height)
        }
        let expected = width * height * 4
        guard floats.count == expected else {
            throw RawRadiometricError.invalidSampleCount(expected: expected, actual: floats.count)
        }
        var pixels: [LinearRGBPixel] = []
        pixels.reserveCapacity(width * height)
        var idx = 0
        while idx < expected {
            let rf = floats[idx]
            let gf = floats[idx + 1]
            let bf = floats[idx + 2]
            let r = rf.isFinite ? max(0.0, Double(rf)) : 0.0
            let g = gf.isFinite ? max(0.0, Double(gf)) : 0.0
            let b = bf.isFinite ? max(0.0, Double(bf)) : 0.0
            let sat = (rf >= saturationThreshold) || (gf >= saturationThreshold) || (bf >= saturationThreshold)
            pixels.append(LinearRGBPixel(r: r, g: g, b: b, isSaturated: sat))
            idx += 4
        }
        return try LinearRGBImageBuffer(width: width, height: height, pixels: pixels)
    }
}

/// Converts raw Bayer CFA samples into demosaic-free 2x2 super-pixel linear RGB buffers.
/// Avoiding demosaicking preserves strict photon-count linearity for ROI statistics.
public struct BayerLinearizer: Sendable {
    public init() {}

    public func superPixelLinearize(
        buffer: BayerRawBuffer,
        roi: ROIRectNormalized? = nil
    ) throws -> LinearRGBImageBuffer {
        let quadW = buffer.width / 2
        let quadH = buffer.height / 2

        let startQX: Int
        let endQX: Int
        let startQY: Int
        let endQY: Int

        if let roi {
            let sx = max(0, min(quadW - 1, Int(floor(roi.x * Double(quadW)))))
            let sy = max(0, min(quadH - 1, Int(floor(roi.y * Double(quadH)))))
            let wq = max(1, min(quadW - sx, Int(floor(roi.width * Double(quadW)))))
            let hq = max(1, min(quadH - sy, Int(floor(roi.height * Double(quadH)))))
            startQX = sx
            endQX = sx + wq
            startQY = sy
            endQY = sy + hq
        } else {
            startQX = 0
            endQX = quadW
            startQY = 0
            endQY = quadH
        }

        let outW = endQX - startQX
        let outH = endQY - startQY
        let bl = buffer.blackLevel
        let wl = buffer.whiteLevel
        let satRawThreshold = wl * buffer.saturationFraction
        let invSpan0 = 1.0 / (wl - bl[0])
        let invSpan1 = 1.0 / (wl - bl[1])
        let invSpan2 = 1.0 / (wl - bl[2])
        let invSpan3 = 1.0 / (wl - bl[3])

        var pixels: [LinearRGBPixel] = []
        pixels.reserveCapacity(outW * outH)

        for qy in startQY..<endQY {
            let y0 = qy * 2
            let row0 = y0 * buffer.width
            let row1 = (y0 + 1) * buffer.width
            for qx in startQX..<endQX {
                let x0 = qx * 2
                let raw0 = Double(buffer.samples[row0 + x0])
                let raw1 = Double(buffer.samples[row0 + x0 + 1])
                let raw2 = Double(buffer.samples[row1 + x0])
                let raw3 = Double(buffer.samples[row1 + x0 + 1])

                let isSat = raw0 >= satRawThreshold
                    || raw1 >= satRawThreshold
                    || raw2 >= satRawThreshold
                    || raw3 >= satRawThreshold

                let v0 = max(0.0, (raw0 - bl[0]) * invSpan0)
                let v1 = max(0.0, (raw1 - bl[1]) * invSpan1)
                let v2 = max(0.0, (raw2 - bl[2]) * invSpan2)
                let v3 = max(0.0, (raw3 - bl[3]) * invSpan3)

                let r: Double
                let g: Double
                let b: Double
                switch buffer.pattern {
                case .rggb:
                    r = v0
                    g = 0.5 * (v1 + v2)
                    b = v3
                case .bggr:
                    b = v0
                    g = 0.5 * (v1 + v2)
                    r = v3
                case .grbg:
                    g = 0.5 * (v0 + v3)
                    r = v1
                    b = v2
                case .gbrg:
                    g = 0.5 * (v0 + v3)
                    b = v1
                    r = v2
                }
                pixels.append(LinearRGBPixel(r: r, g: g, b: b, isSaturated: isSat))
            }
        }

        return try LinearRGBImageBuffer(width: outW, height: outH, pixels: pixels)
    }
}

// MARK: - Linear Statistics & Linear Flash Subtraction

/// Robust linear-light ROI statistics computed exclusively on non-saturated pixels.
public struct LinearChannelStats: Codable, Equatable, Sendable {
    public let meanR: Double
    public let meanG: Double
    public let meanB: Double
    public let medianR: Double
    public let medianG: Double
    public let medianB: Double
    public let trimmedMeanR: Double
    public let trimmedMeanG: Double
    public let trimmedMeanB: Double
    public let p10Luminance: Double
    public let p50Luminance: Double
    public let p90Luminance: Double
    public let iqrLuminance: Double
    public let clippedRatio: Double
    public let validPixelCount: Int
    public let totalPixelCount: Int

    public init(
        meanR: Double,
        meanG: Double,
        meanB: Double,
        medianR: Double,
        medianG: Double,
        medianB: Double,
        trimmedMeanR: Double,
        trimmedMeanG: Double,
        trimmedMeanB: Double,
        p10Luminance: Double,
        p50Luminance: Double,
        p90Luminance: Double,
        iqrLuminance: Double,
        clippedRatio: Double,
        validPixelCount: Int,
        totalPixelCount: Int
    ) {
        self.meanR = meanR
        self.meanG = meanG
        self.meanB = meanB
        self.medianR = medianR
        self.medianG = medianG
        self.medianB = medianB
        self.trimmedMeanR = trimmedMeanR
        self.trimmedMeanG = trimmedMeanG
        self.trimmedMeanB = trimmedMeanB
        self.p10Luminance = p10Luminance
        self.p50Luminance = p50Luminance
        self.p90Luminance = p90Luminance
        self.iqrLuminance = iqrLuminance
        self.clippedRatio = clippedRatio
        self.validPixelCount = validPixelCount
        self.totalPixelCount = totalPixelCount
    }

    enum CodingKeys: String, CodingKey {
        case meanR = "mean_r"
        case meanG = "mean_g"
        case meanB = "mean_b"
        case medianR = "median_r"
        case medianG = "median_g"
        case medianB = "median_b"
        case trimmedMeanR = "trimmed_mean_r"
        case trimmedMeanG = "trimmed_mean_g"
        case trimmedMeanB = "trimmed_mean_b"
        case p10Luminance = "p10_luminance"
        case p50Luminance = "p50_luminance"
        case p90Luminance = "p90_luminance"
        case iqrLuminance = "iqr_luminance"
        case clippedRatio = "clipped_ratio"
        case validPixelCount = "valid_pixel_count"
        case totalPixelCount = "total_pixel_count"
    }
}

/// Exposure-normalized linear flash-minus-ambient radiometric difference.
public struct LinearFlashDelta: Codable, Equatable, Sendable {
    public let deltaR: Double
    public let deltaG: Double
    public let deltaB: Double
    public let deltaLuminance: Double
    /// Ratio `deltaLuminance / (ambientNormalizedLuminance + eps)`.
    /// Values `< 0.15` indicate ambient illumination overwhelms the flash contribution.
    public let flashContributionRatio: Double
    public let isExposureNormalized: Bool
    public let ambientExposureScale: Double?
    public let flashExposureScale: Double?
    public let distanceMeters: Double?
    public let illuminationMode: IlluminationMode
    public let qualityWarning: String?

    public init(
        deltaR: Double,
        deltaG: Double,
        deltaB: Double,
        deltaLuminance: Double,
        flashContributionRatio: Double,
        isExposureNormalized: Bool,
        ambientExposureScale: Double? = nil,
        flashExposureScale: Double? = nil,
        distanceMeters: Double? = nil,
        illuminationMode: IlluminationMode = .trueToneFlash,
        qualityWarning: String? = nil
    ) {
        self.deltaR = deltaR
        self.deltaG = deltaG
        self.deltaB = deltaB
        self.deltaLuminance = deltaLuminance
        self.flashContributionRatio = flashContributionRatio
        self.isExposureNormalized = isExposureNormalized
        self.ambientExposureScale = ambientExposureScale
        self.flashExposureScale = flashExposureScale
        self.distanceMeters = distanceMeters
        self.illuminationMode = illuminationMode
        self.qualityWarning = qualityWarning
    }

    /// Exposure-invariant chromaticity ratio `(R/G, B/G)` of the isolated flash component.
    public var flashChromaticityRG: Double? {
        guard deltaG > 1e-6 else { return nil }
        return deltaR / deltaG
    }

    public var flashChromaticityBG: Double? {
        guard deltaG > 1e-6 else { return nil }
        return deltaB / deltaG
    }

    enum CodingKeys: String, CodingKey {
        case deltaR = "delta_r"
        case deltaG = "delta_g"
        case deltaB = "delta_b"
        case deltaLuminance = "delta_luminance"
        case flashContributionRatio = "flash_contribution_ratio"
        case isExposureNormalized = "is_exposure_normalized"
        case ambientExposureScale = "ambient_exposure_scale"
        case flashExposureScale = "flash_exposure_scale"
        case distanceMeters = "distance_meters"
        case illuminationMode = "illumination_mode"
        case qualityWarning = "quality_warning"
    }
}

/// Combined radiometric & colorimetric feature bundle stored optionally on `FeatureSet`.
public struct RawRadiometricFeatureSet: Codable, Equatable, Sendable {
    public let ambientLinear: LinearChannelStats
    public let flashLinear: LinearChannelStats
    public let linearFlashDelta: LinearFlashDelta
    public let ambientLab: RobustLabStats?
    public let flashOnlyLab: RobustLabStats?
    public let calibrationProfileId: String?
    public let usedColorCheckerCalibration: Bool

    public init(
        ambientLinear: LinearChannelStats,
        flashLinear: LinearChannelStats,
        linearFlashDelta: LinearFlashDelta,
        ambientLab: RobustLabStats? = nil,
        flashOnlyLab: RobustLabStats? = nil,
        calibrationProfileId: String? = nil,
        usedColorCheckerCalibration: Bool = false
    ) {
        self.ambientLinear = ambientLinear
        self.flashLinear = flashLinear
        self.linearFlashDelta = linearFlashDelta
        self.ambientLab = ambientLab
        self.flashOnlyLab = flashOnlyLab
        self.calibrationProfileId = calibrationProfileId
        self.usedColorCheckerCalibration = usedColorCheckerCalibration
    }

    enum CodingKeys: String, CodingKey {
        case ambientLinear = "ambient_linear"
        case flashLinear = "flash_linear"
        case linearFlashDelta = "linear_flash_delta"
        case ambientLab = "ambient_lab"
        case flashOnlyLab = "flash_only_lab"
        case calibrationProfileId = "calibration_profile_id"
        case usedColorCheckerCalibration = "used_colorchecker_calibration"
    }
}

public struct RawRadiometricProcessor: Sendable {
    public let trimFraction: Double
    public let minFlashContributionRatio: Double

    public init(trimFraction: Double = 0.20, minFlashContributionRatio: Double = 0.15) {
        self.trimFraction = min(0.45, max(0.0, trimFraction))
        self.minFlashContributionRatio = max(0.0, minFlashContributionRatio)
    }

    public func computeLinearStats(from buffer: LinearRGBImageBuffer) throws -> LinearChannelStats {
        let total = buffer.pixels.count
        guard total > 0 else {
            throw RawRadiometricError.noValidPixels
        }

        var rs: [Double] = []
        var gs: [Double] = []
        var bs: [Double] = []
        var lums: [Double] = []
        rs.reserveCapacity(total)
        gs.reserveCapacity(total)
        bs.reserveCapacity(total)
        lums.reserveCapacity(total)

        var clipped = 0
        for px in buffer.pixels {
            if px.isSaturated {
                clipped += 1
                continue
            }
            rs.append(px.r)
            gs.append(px.g)
            bs.append(px.b)
            lums.append(px.linearLuminance)
        }

        let clippedRatio = Double(clipped) / Double(total)
        // If every pixel is saturated, fall back to all pixels so downstream quality guards can report clipping
        if rs.isEmpty {
            for px in buffer.pixels {
                rs.append(px.r)
                gs.append(px.g)
                bs.append(px.b)
                lums.append(px.linearLuminance)
            }
        }

        rs.sort()
        gs.sort()
        bs.sort()
        lums.sort()

        let n = Double(rs.count)
        let meanR = rs.reduce(0, +) / n
        let meanG = gs.reduce(0, +) / n
        let meanB = bs.reduce(0, +) / n

        let p25 = percentile(sorted: lums, p: 0.25)
        let p75 = percentile(sorted: lums, p: 0.75)

        return LinearChannelStats(
            meanR: round6(meanR),
            meanG: round6(meanG),
            meanB: round6(meanB),
            medianR: round6(percentile(sorted: rs, p: 0.50)),
            medianG: round6(percentile(sorted: gs, p: 0.50)),
            medianB: round6(percentile(sorted: bs, p: 0.50)),
            trimmedMeanR: round6(trimmedMean(sorted: rs, fraction: trimFraction)),
            trimmedMeanG: round6(trimmedMean(sorted: gs, fraction: trimFraction)),
            trimmedMeanB: round6(trimmedMean(sorted: bs, fraction: trimFraction)),
            p10Luminance: round6(percentile(sorted: lums, p: 0.10)),
            p50Luminance: round6(percentile(sorted: lums, p: 0.50)),
            p90Luminance: round6(percentile(sorted: lums, p: 0.90)),
            iqrLuminance: round6(p75 - p25),
            clippedRatio: round6(clippedRatio),
            validPixelCount: total - clipped,
            totalPixelCount: total
        )
    }

    /// Computes exposure-normalized linear flash subtraction:
    /// `I_flash_only = I_flash / (t_f * ISO_f) - I_ambient / (t_a * ISO_a)`
    /// optionally multiplied by `distanceMeters^2` when distance is provided.
    public func computeLinearFlashDelta(
        ambientStats: LinearChannelStats,
        flashStats: LinearChannelStats,
        ambientMeta: RawExposureMetadata? = nil,
        flashMeta: RawExposureMetadata? = nil,
        distanceMeters: Double? = nil
    ) -> LinearFlashDelta {
        let ambScale = ambientMeta?.exposureScale
        let flScale = flashMeta?.exposureScale
        let isNormalized = (ambScale != nil && flScale != nil)

        // Normalize flash into ambient-equivalent exposure units (`ambFactor = 1.0`, `flFactor = a / f`)
        // so linear RGB deltas stay in scene-referred `[0, 1+]` sensor scale for accurate CIE L*a*b* lightness.
        let ambFactor = 1.0
        let flFactor: Double
        var exposureRatio: Double = 1.0
        if let a = ambScale, let f = flScale {
            flFactor = a / f
            exposureRatio = max(a / f, f / a)
        } else {
            flFactor = 1.0
        }

        let distanceFactor: Double
        if let d = distanceMeters, d.isFinite, d > 0.02, d < 5.0 {
            // Normalize inverse-square falloff relative to a reference working distance of 0.15 m (15 cm).
            let refDist = 0.15
            distanceFactor = (d / refDist) * (d / refDist)
        } else {
            distanceFactor = 1.0
        }

        // Use robust trimmed mean to suppress localized specular glints and scratches.
        let ambR = ambientStats.trimmedMeanR * ambFactor
        let ambG = ambientStats.trimmedMeanG * ambFactor
        let ambB = ambientStats.trimmedMeanB * ambFactor
        let ambY = 0.2126 * ambR + 0.7152 * ambG + 0.0722 * ambB

        let flR = flashStats.trimmedMeanR * flFactor
        let flG = flashStats.trimmedMeanG * flFactor
        let flB = flashStats.trimmedMeanB * flFactor

        let dR = (flR - ambR) * distanceFactor
        let dG = (flG - ambG) * distanceFactor
        let dB = (flB - ambB) * distanceFactor
        let dY = 0.2126 * dR + 0.7152 * dG + 0.0722 * dB

        let rawDY = 0.2126 * (flR - ambR) + 0.7152 * (flG - ambG) + 0.0722 * (flB - ambB)
        let contributionRatio = rawDY / (max(0.0, ambY) + 1e-6)

        var warnings: [String] = []
        if flashStats.clippedRatio >= 0.35 {
            warnings.append(String(format: "フラッシュRAW画像の飽和率が高い（%.0f%%）ため線形差分の信頼性が低下しています。", flashStats.clippedRatio * 100))
        }
        if contributionRatio < minFlashContributionRatio {
            warnings.append(String(format: "外光に対してフラッシュ寄与比が低い（η=%.2f < %.2f）ため、差分ノイズが増幅している可能性があります。", contributionRatio, minFlashContributionRatio))
        }
        if exposureRatio > 4.0 {
            warnings.append(String(format: "通常光とフラッシュ間で露光比が大きく変動（%.1f倍）しました。露光固定を保つため「固定出力 Torch パルス」モードを推奨します。", exposureRatio))
        }

        return LinearFlashDelta(
            deltaR: round6(dR),
            deltaG: round6(dG),
            deltaB: round6(dB),
            deltaLuminance: round6(dY),
            flashContributionRatio: round6(contributionRatio),
            isExposureNormalized: isNormalized,
            ambientExposureScale: ambScale.map(round6),
            flashExposureScale: flScale.map(round6),
            distanceMeters: distanceMeters.map(round6),
            illuminationMode: flashMeta?.illuminationMode ?? .trueToneFlash,
            qualityWarning: warnings.isEmpty ? nil : warnings.joined(separator: " ")
        )
    }

    /// Recommends a retry Torch intensity level (`0.01...1.0`) when an initial fixed-level Torch pulse
    /// clips the sensor at close range or yields too little flash SNR at long range.
    /// Returns `nil` when the current Torch level is already within the linear sweet spot.
    public func recommendedRetryTorchLevel(
        currentLevel: Float,
        flashClippedRatio: Double,
        flashContributionRatio: Double?
    ) -> Float? {
        if flashClippedRatio >= 0.20 && currentLevel > 0.05 {
            // Heavy close-range saturation: step down aggressively while keeping exposure lock identical
            return flashClippedRatio >= 0.70 ? 0.04 : max(0.04, currentLevel * 0.3)
        }
        if let eta = flashContributionRatio,
           eta < minFlashContributionRatio,
           flashClippedRatio < 0.05,
           currentLevel < 0.60 {
            return min(0.75, max(0.60, currentLevel * 3.0))
        }
        return nil
    }

    /// Evaluates radiometric linearity (`R^2`) against known neutral patch reflectances (e.g., ColorChecker bottom 6 patches).
    public func evaluateGrayLinearityR2(
        measuredLinearY: [Double],
        referenceReflectanceY: [Double]
    ) -> Double {
        guard measuredLinearY.count == referenceReflectanceY.count,
              measuredLinearY.count >= 2 else {
            return 0.0
        }
        let n = Double(measuredLinearY.count)
        let meanX = referenceReflectanceY.reduce(0, +) / n
        let meanY = measuredLinearY.reduce(0, +) / n

        var sxx = 0.0
        var sxy = 0.0
        var syy = 0.0
        for i in 0..<measuredLinearY.count {
            let dx = referenceReflectanceY[i] - meanX
            let dy = measuredLinearY[i] - meanY
            sxx += dx * dx
            sxy += dx * dy
            syy += dy * dy
        }
        guard sxx > 1e-12, syy > 1e-12 else { return 0.0 }
        let r = sxy / sqrt(sxx * syy)
        return round6(r * r)
    }

    private func percentile(sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0.0 }
        if sorted.count == 1 { return sorted[0] }
        let pos = min(1.0, max(0.0, p)) * Double(sorted.count - 1)
        let lo = Int(floor(pos))
        let hi = Int(ceil(pos))
        let frac = pos - Double(lo)
        return sorted[lo] * (1.0 - frac) + sorted[hi] * frac
    }

    private func trimmedMean(sorted: [Double], fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0.0 }
        let trimCount = Int(floor(Double(sorted.count) * fraction))
        guard trimCount * 2 < sorted.count else {
            return percentile(sorted: sorted, p: 0.50)
        }
        let slice = sorted[trimCount..<(sorted.count - trimCount)]
        return slice.reduce(0, +) / Double(slice.count)
    }

    private func round6(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return (value * 1_000_000.0).rounded() / 1_000_000.0
    }
}
