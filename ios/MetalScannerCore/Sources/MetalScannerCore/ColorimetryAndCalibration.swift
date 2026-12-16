import Foundation

// MARK: - Phase 2: CIE L*a*b* Colorimetry & Finlayson RPCC Calibration (Issue #2)

public struct CIEXYZ: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let z: Double

    public init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    /// CIE 1931 2-degree standard illuminant D65 reference white (Y = 1.0).
    public static let d65White = CIEXYZ(x: 0.95047, y: 1.00000, z: 1.08883)
    /// CIE 1931 2-degree standard illuminant D50 reference white (Y = 1.0).
    public static let d50White = CIEXYZ(x: 0.96422, y: 1.00000, z: 0.82521)
}

public struct CIELab: Codable, Equatable, Sendable {
    public let l: Double
    public let a: Double
    public let b: Double

    public init(l: Double, a: Double, b: Double) {
        self.l = l
        self.a = a
        self.b = b
    }

    /// CIE cylindrical chroma C*_ab = sqrt(a*^2 + b*^2).
    public var chroma: Double {
        sqrt(a * a + b * b)
    }

    /// CIE hue angle h_ab in degrees `[0, 360)`.
    public var hueAngleDegrees: Double {
        var deg = atan2(b, a) * 180.0 / .pi
        if deg < 0 { deg += 360.0 }
        return deg
    }
}

/// Robust CIE L*a*b* summary computed over non-saturated linear ROI pixels.
public struct RobustLabStats: Codable, Equatable, Sendable {
    public let medianL: Double
    public let medianA: Double
    public let medianB: Double
    public let medianChroma: Double
    public let hueAngleDegrees: Double
    public let trimmedMeanL: Double
    public let trimmedMeanA: Double
    public let trimmedMeanB: Double
    public let p10L: Double
    public let p90L: Double
    public let iqrL: Double
    public let iqrA: Double
    public let iqrB: Double
    public let clippedRatio: Double
    public let validPixelCount: Int

    public init(
        medianL: Double,
        medianA: Double,
        medianB: Double,
        medianChroma: Double,
        hueAngleDegrees: Double,
        trimmedMeanL: Double,
        trimmedMeanA: Double,
        trimmedMeanB: Double,
        p10L: Double,
        p90L: Double,
        iqrL: Double,
        iqrA: Double,
        iqrB: Double,
        clippedRatio: Double,
        validPixelCount: Int
    ) {
        self.medianL = medianL
        self.medianA = medianA
        self.medianB = medianB
        self.medianChroma = medianChroma
        self.hueAngleDegrees = hueAngleDegrees
        self.trimmedMeanL = trimmedMeanL
        self.trimmedMeanA = trimmedMeanA
        self.trimmedMeanB = trimmedMeanB
        self.p10L = p10L
        self.p90L = p90L
        self.iqrL = iqrL
        self.iqrA = iqrA
        self.iqrB = iqrB
        self.clippedRatio = clippedRatio
        self.validPixelCount = validPixelCount
    }

    public var medianLab: CIELab {
        CIELab(l: medianL, a: medianA, b: medianB)
    }

    enum CodingKeys: String, CodingKey {
        case medianL = "median_l"
        case medianA = "median_a"
        case medianB = "median_b"
        case medianChroma = "median_chroma"
        case hueAngleDegrees = "hue_angle_degrees"
        case trimmedMeanL = "trimmed_mean_l"
        case trimmedMeanA = "trimmed_mean_a"
        case trimmedMeanB = "trimmed_mean_b"
        case p10L = "p10_l"
        case p90L = "p90_l"
        case iqrL = "iqr_l"
        case iqrA = "iqr_a"
        case iqrB = "iqr_b"
        case clippedRatio = "clipped_ratio"
        case validPixelCount = "valid_pixel_count"
    }
}

/// Deterministic CIE colorimetry conversions, Bradford adaptation, and CIEDE2000 color difference.
public struct ColorimetryEngine: Sendable {
    public init() {}

    /// Converts sRGB component `[0, 1]` to linear light `[0, 1]` (IEC 61966-2-1).
    public func sRGBToLinear(_ c: Double) -> Double {
        let clamped = max(0.0, c)
        if clamped <= 0.04045 {
            return clamped / 12.92
        }
        return pow((clamped + 0.055) / 1.055, 2.4)
    }

    /// Converts linear sRGB `(r, g, b)` to CIE XYZ (D65, 2°).
    public func linearSRGBToXYZ_D65(r: Double, g: Double, b: Double) -> CIEXYZ {
        CIEXYZ(
            x: 0.4124564 * r + 0.3575761 * g + 0.1804375 * b,
            y: 0.2126729 * r + 0.7151522 * g + 0.0721750 * b,
            z: 0.0193339 * r + 0.1191920 * g + 0.9503041 * b
        )
    }

    /// Converts CIE XYZ (D65) to linear sRGB `(r, g, b)`.
    public func xyzD65ToLinearSRGB(_ xyz: CIEXYZ) -> (r: Double, g: Double, b: Double) {
        let r = 3.2404542 * xyz.x - 1.5371385 * xyz.y - 0.4985314 * xyz.z
        let g = -0.9692660 * xyz.x + 1.8760108 * xyz.y + 0.0415560 * xyz.z
        let b = 0.0556434 * xyz.x - 0.2040259 * xyz.y + 1.0572252 * xyz.z
        return (r, g, b)
    }

    /// Bradford chromatic adaptation from D50 to D65 (used when converting DNG ForwardMatrix PCS XYZ to D65).
    public func adaptD50ToD65(_ xyzD50: CIEXYZ) -> CIEXYZ {
        CIEXYZ(
            x: 0.9555766 * xyzD50.x - 0.0230393 * xyzD50.y + 0.0631636 * xyzD50.z,
            y: -0.0282895 * xyzD50.x + 1.0099416 * xyzD50.y + 0.0210077 * xyzD50.z,
            z: 0.0122982 * xyzD50.x - 0.0204830 * xyzD50.y + 1.3299098 * xyzD50.z
        )
    }

    /// Converts CIE XYZ to CIE L*a*b* with respect to the specified reference white.
    public func xyzToLab(_ xyz: CIEXYZ, white: CIEXYZ = .d65White) -> CIELab {
        let fx = labF(max(0.0, xyz.x / white.x))
        let fy = labF(max(0.0, xyz.y / white.y))
        let fz = labF(max(0.0, xyz.z / white.z))
        return CIELab(
            l: 116.0 * fy - 16.0,
            a: 500.0 * (fx - fy),
            b: 200.0 * (fy - fz)
        )
    }

    /// Converts CIE L*a*b* back to CIE XYZ with respect to the specified reference white.
    public func labToXYZ(_ lab: CIELab, white: CIEXYZ = .d65White) -> CIEXYZ {
        let fy = (lab.l + 16.0) / 116.0
        let fx = fy + lab.a / 500.0
        let fz = fy - lab.b / 200.0
        return CIEXYZ(
            x: white.x * labFInv(fx),
            y: white.y * labFInv(fy),
            z: white.z * labFInv(fz)
        )
    }

    /// Computes CIEDE2000 (`ΔE_00`) perceptual color difference per Sharma, Wu, Dalal (2005).
    public func deltaE2000(_ lab1: CIELab, _ lab2: CIELab, kL: Double = 1.0, kC: Double = 1.0, kH: Double = 1.0) -> Double {
        let l1 = lab1.l, a1 = lab1.a, b1 = lab1.b
        let l2 = lab2.l, a2 = lab2.a, b2 = lab2.b

        let c1 = sqrt(a1 * a1 + b1 * b1)
        let c2 = sqrt(a2 * a2 + b2 * b2)
        let cBar = 0.5 * (c1 + c2)
        let cBar7 = pow(cBar, 7.0)
        let pow25_7 = pow(25.0, 7.0)
        let g = 0.5 * (1.0 - sqrt(cBar7 / (cBar7 + pow25_7)))

        let a1Prime = (1.0 + g) * a1
        let a2Prime = (1.0 + g) * a2
        let c1Prime = sqrt(a1Prime * a1Prime + b1 * b1)
        let c2Prime = sqrt(a2Prime * a2Prime + b2 * b2)

        func huePrime(_ aP: Double, _ bVal: Double) -> Double {
            if abs(aP) < 1e-12 && abs(bVal) < 1e-12 { return 0.0 }
            var deg = atan2(bVal, aP) * 180.0 / .pi
            if deg < 0 { deg += 360.0 }
            return deg
        }

        let h1Prime = huePrime(a1Prime, b1)
        let h2Prime = huePrime(a2Prime, b2)

        let deltaLPrime = l2 - l1
        let deltaCPrime = c2Prime - c1Prime

        let deltahPrime: Double
        if c1Prime * c2Prime < 1e-12 {
            deltahPrime = 0.0
        } else {
            let diff = h2Prime - h1Prime
            if abs(diff) <= 180.0 {
                deltahPrime = diff
            } else if diff > 180.0 {
                deltahPrime = diff - 360.0
            } else {
                deltahPrime = diff + 360.0
            }
        }
        let deltaHPrime = 2.0 * sqrt(c1Prime * c2Prime) * sin((deltahPrime * 0.5) * .pi / 180.0)

        let lBarPrime = 0.5 * (l1 + l2)
        let cBarPrime = 0.5 * (c1Prime + c2Prime)

        let hBarPrime: Double
        if c1Prime * c2Prime < 1e-12 {
            hBarPrime = h1Prime + h2Prime
        } else if abs(h1Prime - h2Prime) <= 180.0 {
            hBarPrime = 0.5 * (h1Prime + h2Prime)
        } else if (h1Prime + h2Prime) < 360.0 {
            hBarPrime = 0.5 * (h1Prime + h2Prime + 360.0)
        } else {
            hBarPrime = 0.5 * (h1Prime + h2Prime - 360.0)
        }

        let degToRad = Double.pi / 180.0
        let t = 1.0
            - 0.17 * cos((hBarPrime - 30.0) * degToRad)
            + 0.24 * cos((2.0 * hBarPrime) * degToRad)
            + 0.32 * cos((3.0 * hBarPrime + 6.0) * degToRad)
            - 0.20 * cos((4.0 * hBarPrime - 63.0) * degToRad)

        let deltaTheta = 30.0 * exp(-pow((hBarPrime - 275.0) / 25.0, 2.0))
        let cBarPrime7 = pow(cBarPrime, 7.0)
        let rC = 2.0 * sqrt(cBarPrime7 / (cBarPrime7 + pow25_7))

        let lBarMinus50Sq = pow(lBarPrime - 50.0, 2.0)
        let sL = 1.0 + (0.015 * lBarMinus50Sq) / sqrt(20.0 + lBarMinus50Sq)
        let sC = 1.0 + 0.045 * cBarPrime
        let sH = 1.0 + 0.015 * cBarPrime * t
        let rT = -sin(2.0 * deltaTheta * degToRad) * rC

        let termL = deltaLPrime / (kL * sL)
        let termC = deltaCPrime / (kC * sC)
        let termH = deltaHPrime / (kH * sH)

        let sum = termL * termL + termC * termC + termH * termH + rT * termC * termH
        return sqrt(max(0.0, sum))
    }

    /// Computes robust CIE L*a*b* statistics from a linear RGB image buffer using an optional calibration profile.
    public func computeRobustLabStats(
        from buffer: LinearRGBImageBuffer,
        calibration: ColorCalibrationProfile? = nil,
        trimFraction: Double = 0.20
    ) -> RobustLabStats {
        let total = buffer.pixels.count
        var ls: [Double] = []
        var aVals: [Double] = []
        var bVals: [Double] = []
        ls.reserveCapacity(total)
        aVals.reserveCapacity(total)
        bVals.reserveCapacity(total)

        var clipped = 0
        for px in buffer.pixels {
            if px.isSaturated {
                clipped += 1
                continue
            }
            let xyz: CIEXYZ
            if let calibration {
                xyz = calibration.apply(linearR: px.r, linearG: px.g, linearB: px.b)
            } else {
                xyz = linearSRGBToXYZ_D65(r: px.r, g: px.g, b: px.b)
            }
            let lab = xyzToLab(xyz, white: .d65White)
            ls.append(lab.l)
            aVals.append(lab.a)
            bVals.append(lab.b)
        }

        let validCount = ls.count
        if ls.isEmpty {
            for px in buffer.pixels {
                let xyz = calibration?.apply(linearR: px.r, linearG: px.g, linearB: px.b)
                    ?? linearSRGBToXYZ_D65(r: px.r, g: px.g, b: px.b)
                let lab = xyzToLab(xyz, white: .d65White)
                ls.append(lab.l)
                aVals.append(lab.a)
                bVals.append(lab.b)
            }
        }

        ls.sort()
        aVals.sort()
        bVals.sort()

        let medL = percentile(sorted: ls, p: 0.50)
        let medA = percentile(sorted: aVals, p: 0.50)
        let medB = percentile(sorted: bVals, p: 0.50)
        let medLab = CIELab(l: medL, a: medA, b: medB)

        return RobustLabStats(
            medianL: round4(medL),
            medianA: round4(medA),
            medianB: round4(medB),
            medianChroma: round4(medLab.chroma),
            hueAngleDegrees: round4(medLab.hueAngleDegrees),
            trimmedMeanL: round4(trimmedMean(sorted: ls, fraction: trimFraction)),
            trimmedMeanA: round4(trimmedMean(sorted: aVals, fraction: trimFraction)),
            trimmedMeanB: round4(trimmedMean(sorted: bVals, fraction: trimFraction)),
            p10L: round4(percentile(sorted: ls, p: 0.10)),
            p90L: round4(percentile(sorted: ls, p: 0.90)),
            iqrL: round4(percentile(sorted: ls, p: 0.75) - percentile(sorted: ls, p: 0.25)),
            iqrA: round4(percentile(sorted: aVals, p: 0.75) - percentile(sorted: aVals, p: 0.25)),
            iqrB: round4(percentile(sorted: bVals, p: 0.75) - percentile(sorted: bVals, p: 0.25)),
            clippedRatio: round4(total > 0 ? Double(clipped) / Double(total) : 0.0),
            validPixelCount: validCount
        )
    }

    /// Computes CIE L*a*b* of an isolated linear flash-minus-ambient RGB triplet.
    public func computeLabFromLinearTriplet(
        r: Double,
        g: Double,
        b: Double,
        calibration: ColorCalibrationProfile? = nil
    ) -> CIELab {
        let cr = max(0.0, r)
        let cg = max(0.0, g)
        let cb = max(0.0, b)
        let xyz = calibration?.apply(linearR: cr, linearG: cg, linearB: cb)
            ?? linearSRGBToXYZ_D65(r: cr, g: cg, b: cb)
        return xyzToLab(xyz, white: .d65White)
    }

    private func labF(_ t: Double) -> Double {
        let delta = 6.0 / 29.0
        let delta3 = delta * delta * delta
        if t > delta3 {
            return cbrt(t)
        }
        return t / (3.0 * delta * delta) + 4.0 / 29.0
    }

    private func labFInv(_ f: Double) -> Double {
        let delta = 6.0 / 29.0
        if f > delta {
            return f * f * f
        }
        return 3.0 * delta * delta * (f - 4.0 / 29.0)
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

    private func round4(_ v: Double) -> Double {
        guard v.isFinite else { return 0.0 }
        return (v * 10_000.0).rounded() / 10_000.0
    }
}

// MARK: - ColorChecker 24 Reference & Finlayson Root-Polynomial Calibration

public struct ColorCheckerPatchReference: Equatable, Sendable {
    public let index: Int
    public let name: String
    public let labD50: CIELab
    public let xyzD65: CIEXYZ
    public let labD65: CIELab
}

/// Standard 24-patch Calibrite / X-Rite ColorChecker Classic (post-Nov 2014) reference values.
public enum ColorCheckerReference {
    /// Post-Nov 2014 ColorChecker Classic D50 2° CIE L*a*b* reference targets.
    private static let rawD50Patches: [(String, Double, Double, Double)] = [
        ("Dark Skin", 37.54, 14.37, 14.92),
        ("Light Skin", 64.66, 19.27, 17.50),
        ("Blue Sky", 49.32, -3.82, -22.54),
        ("Foliage", 43.46, -12.74, 22.72),
        ("Blue Flower", 54.94, 9.61, -24.79),
        ("Bluish Green", 70.48, -32.26, -0.37),
        ("Orange", 62.73, 35.83, 56.50),
        ("Purplish Blue", 39.43, 10.75, -45.17),
        ("Moderate Red", 50.57, 48.64, 16.67),
        ("Purple", 30.10, 22.54, -20.87),
        ("Yellow Green", 71.77, -24.13, 58.19),
        ("Orange Yellow", 71.51, 18.24, 67.37),
        ("Blue", 28.37, 15.42, -49.80),
        ("Green", 54.38, -39.72, 32.27),
        ("Red", 42.43, 51.05, 28.62),
        ("Yellow", 81.80, 2.67, 80.41),
        ("Magenta", 50.63, 51.28, -14.12),
        ("Cyan", 49.57, -29.71, -28.32),
        ("White 9.5", 95.19, -1.03, 2.93),
        ("Neutral 8", 81.29, -0.57, 0.44),
        ("Neutral 6.5", 66.89, -0.75, -0.06),
        ("Neutral 5", 50.76, -0.13, 0.14),
        ("Neutral 3.5", 35.63, -0.46, -0.48),
        ("Black 2", 20.64, 0.07, -0.46)
    ]

    public static let patches: [ColorCheckerPatchReference] = {
        let engine = ColorimetryEngine()
        return rawD50Patches.enumerated().map { idx, item in
            let lab50 = CIELab(l: item.1, a: item.2, b: item.3)
            let xyz50 = engine.labToXYZ(lab50, white: .d50White)
            let xyz65 = engine.adaptD50ToD65(xyz50)
            let lab65 = engine.xyzToLab(xyz65, white: .d65White)
            return ColorCheckerPatchReference(
                index: idx,
                name: item.0,
                labD50: lab50,
                xyzD65: xyz65,
                labD65: lab65
            )
        }
    }()

    /// Indices of the bottom neutral gray ramp (White 9.5 down to Black 2).
    public static let neutralPatchIndices: [Int] = [18, 19, 20, 21, 22, 23]
}

public enum ColorCorrectionModelType: String, Codable, Equatable, Sendable {
    case linear3x3 = "linear_3x3"
    /// Finlayson et al. (2015) degree-2 Root-Polynomial Color Correction (6 basis terms, exposure-scale invariant).
    case rootPolynomialDegree2 = "rpcc_degree_2"
    /// Single-point neutral white/gray card diagonal white-balance calibration for isolated Torch LED delta.
    case whiteReference1Point = "white_reference_1pt"

    public var featureDimension: Int {
        switch self {
        case .linear3x3, .whiteReference1Point: return 3
        case .rootPolynomialDegree2: return 6
        }
    }

    public var displayNameJa: String {
        switch self {
        case .linear3x3: return "3×3 CCM"
        case .rootPolynomialDegree2: return "2次 RPCC"
        case .whiteReference1Point: return "1点白色校正"
        }
    }
}

public enum ColorCalibrationError: LocalizedError, Equatable, Sendable {
    case patchCountMismatch(expected: Int, actual: Int)
    case singularMatrix
    case invalidMatrixDimensions
    case insufficientWhiteReferenceSignal

    public var errorDescription: String? {
        switch self {
        case .patchCountMismatch(let expected, let actual):
            return "カラーチャートパッチ数が一致しません（期待: \(expected), 実際: \(actual)）。"
        case .singularMatrix:
            return "校正行列の連立方程式が特異となり解けませんでした（照明・パッチ検出を確認してください）。"
        case .invalidMatrixDimensions:
            return "校正行列の次元が不正です。"
        case .insufficientWhiteReferenceSignal:
            return "白色基準のフラッシュ差分信号が不足または負値でした（白い紙を15〜25cmの距離で撮影してください）。"
        }
    }
}

/// Persisted color calibration profile mapping camera linear RGB to CIE XYZ (D65).
public struct ColorCalibrationProfile: Codable, Equatable, Sendable, Identifiable {
    public let profileId: String
    public let createdAt: Date
    public let illuminationMode: IlluminationMode
    public let lightingEnvId: String?
    public let modelType: ColorCorrectionModelType
    /// 3 rows x `modelType.featureDimension` columns mapping basis(R,G,B) -> [X, Y, Z] (D65).
    public let matrixRows: [[Double]]
    public let ridgeLambda: Double
    public let trainMeanDeltaE00: Double
    public let trainMaxDeltaE00: Double
    public let looMeanDeltaE00: Double
    public let looP95DeltaE00: Double
    public let looMaxDeltaE00: Double
    public let grayLinearityR2: Double

    public var id: String { profileId }

    public init(
        profileId: String = "cal-\(UUID().uuidString.prefix(8).lowercased())",
        createdAt: Date = Date(),
        illuminationMode: IlluminationMode,
        lightingEnvId: String? = nil,
        modelType: ColorCorrectionModelType,
        matrixRows: [[Double]],
        ridgeLambda: Double,
        trainMeanDeltaE00: Double,
        trainMaxDeltaE00: Double,
        looMeanDeltaE00: Double,
        looP95DeltaE00: Double,
        looMaxDeltaE00: Double,
        grayLinearityR2: Double
    ) {
        self.profileId = profileId
        self.createdAt = createdAt
        self.illuminationMode = illuminationMode
        self.lightingEnvId = lightingEnvId
        self.modelType = modelType
        self.matrixRows = matrixRows
        self.ridgeLambda = ridgeLambda
        self.trainMeanDeltaE00 = trainMeanDeltaE00
        self.trainMaxDeltaE00 = trainMaxDeltaE00
        self.looMeanDeltaE00 = looMeanDeltaE00
        self.looP95DeltaE00 = looP95DeltaE00
        self.looMaxDeltaE00 = looMaxDeltaE00
        self.grayLinearityR2 = grayLinearityR2
    }

    /// Expands a linear RGB triplet into the model's homogeneous degree-1 basis vector.
    /// For `rootPolynomialDegree2`: `[R, G, B, sqrt(R*G), sqrt(R*B), sqrt(G*B)]`.
    public static func basis(r: Double, g: Double, b: Double, modelType: ColorCorrectionModelType) -> [Double] {
        let cr = max(0.0, r)
        let cg = max(0.0, g)
        let cb = max(0.0, b)
        switch modelType {
        case .linear3x3, .whiteReference1Point:
            return [cr, cg, cb]
        case .rootPolynomialDegree2:
            return [cr, cg, cb, sqrt(cr * cg), sqrt(cr * cb), sqrt(cg * cb)]
        }
    }

    public func apply(linearR: Double, linearG: Double, linearB: Double) -> CIEXYZ {
        let phi = Self.basis(r: linearR, g: linearG, b: linearB, modelType: modelType)
        guard matrixRows.count == 3, matrixRows.allSatisfy({ $0.count == phi.count }) else {
            return ColorimetryEngine().linearSRGBToXYZ_D65(r: linearR, g: linearG, b: linearB)
        }
        var out = [0.0, 0.0, 0.0]
        for row in 0..<3 {
            var sum = 0.0
            for col in 0..<phi.count {
                sum += matrixRows[row][col] * phi[col]
            }
            out[row] = max(0.0, sum)
        }
        return CIEXYZ(x: out[0], y: out[1], z: out[2])
    }

    public func applyToLab(linearR: Double, linearG: Double, linearB: Double) -> CIELab {
        let xyz = apply(linearR: linearR, linearG: linearG, linearB: linearB)
        return ColorimetryEngine().xyzToLab(xyz, white: .d65White)
    }

    enum CodingKeys: String, CodingKey {
        case profileId = "profile_id"
        case createdAt = "created_at"
        case illuminationMode = "illumination_mode"
        case lightingEnvId = "lighting_env_id"
        case modelType = "model_type"
        case matrixRows = "matrix_rows"
        case ridgeLambda = "ridge_lambda"
        case trainMeanDeltaE00 = "train_mean_delta_e00"
        case trainMaxDeltaE00 = "train_max_delta_e00"
        case looMeanDeltaE00 = "loo_mean_delta_e00"
        case looP95DeltaE00 = "loo_p95_delta_e00"
        case looMaxDeltaE00 = "loo_max_delta_e00"
        case grayLinearityR2 = "gray_linearity_r2"
    }
}

/// Fits a 3x3 CCM or Finlayson degree-2 RPCC model from 24 measured ColorChecker linear RGB patches
/// and validates generalization via Leave-One-Patch-Out (LOO) CIEDE2000 cross-validation.
public struct ColorCheckerCalibrator: Sendable {
    private let colorimetry = ColorimetryEngine()
    private let radiometric = RawRadiometricProcessor()

    public init() {}

    public func calibrate(
        measuredPatches: [(r: Double, g: Double, b: Double)],
        modelType: ColorCorrectionModelType = .rootPolynomialDegree2,
        ridgeLambda: Double = 1e-4,
        illuminationMode: IlluminationMode = .torchPulse,
        lightingEnvId: String? = nil,
        references: [ColorCheckerPatchReference] = ColorCheckerReference.patches
    ) throws -> ColorCalibrationProfile {
        guard measuredPatches.count == references.count, measuredPatches.count >= modelType.featureDimension else {
            throw ColorCalibrationError.patchCountMismatch(
                expected: references.count,
                actual: measuredPatches.count
            )
        }

        let phiAll = measuredPatches.map {
            ColorCalibrationProfile.basis(r: $0.r, g: $0.g, b: $0.b, modelType: modelType)
        }
        let targetXYZ = references.map { $0.xyzD65 }

        let fullMatrix = try fitRidgeMatrix(phi: phiAll, targets: targetXYZ, lambda: ridgeLambda)

        // Training error across all patches
        var trainErrors: [Double] = []
        trainErrors.reserveCapacity(references.count)
        for i in 0..<references.count {
            let predXYZ = multiply(matrixRows: fullMatrix, vector: phiAll[i])
            let predLab = colorimetry.xyzToLab(predXYZ, white: .d65White)
            trainErrors.append(colorimetry.deltaE2000(predLab, references[i].labD65))
        }

        // Leave-One-Patch-Out (24-fold CV) for unbiased generalization check
        var looErrors: [Double] = []
        looErrors.reserveCapacity(references.count)
        for holdout in 0..<references.count {
            var subPhi: [[Double]] = []
            var subTargets: [CIEXYZ] = []
            subPhi.reserveCapacity(references.count - 1)
            subTargets.reserveCapacity(references.count - 1)
            for idx in 0..<references.count where idx != holdout {
                subPhi.append(phiAll[idx])
                subTargets.append(targetXYZ[idx])
            }
            let cvMatrix = try fitRidgeMatrix(phi: subPhi, targets: subTargets, lambda: ridgeLambda)
            let predXYZ = multiply(matrixRows: cvMatrix, vector: phiAll[holdout])
            let predLab = colorimetry.xyzToLab(predXYZ, white: .d65White)
            looErrors.append(colorimetry.deltaE2000(predLab, references[holdout].labD65))
        }

        // Gray ramp radiometric linearity R^2 (bottom 6 neutral patches)
        let grayIndices = ColorCheckerReference.neutralPatchIndices.filter { $0 < measuredPatches.count }
        let grayMeasuredY = grayIndices.map { i -> Double in
            let p = measuredPatches[i]
            return 0.2126 * p.r + 0.7152 * p.g + 0.0722 * p.b
        }
        let grayRefY = grayIndices.map { references[$0].xyzD65.y }
        let grayR2 = radiometric.evaluateGrayLinearityR2(
            measuredLinearY: grayMeasuredY,
            referenceReflectanceY: grayRefY
        )

        let sortedLOO = looErrors.sorted()
        let trainMean = trainErrors.reduce(0, +) / Double(trainErrors.count)
        let looMean = looErrors.reduce(0, +) / Double(looErrors.count)
        let looP95 = percentile(sorted: sortedLOO, p: 0.95)

        return ColorCalibrationProfile(
            illuminationMode: illuminationMode,
            lightingEnvId: lightingEnvId,
            modelType: modelType,
            matrixRows: fullMatrix,
            ridgeLambda: ridgeLambda,
            trainMeanDeltaE00: round4(trainMean),
            trainMaxDeltaE00: round4(trainErrors.max() ?? 0.0),
            looMeanDeltaE00: round4(looMean),
            looP95DeltaE00: round4(looP95),
            looMaxDeltaE00: round4(sortedLOO.last ?? 0.0),
            grayLinearityR2: grayR2
        )
    }

    /// Fits a luminance-preserving diagonal white-balance 3×3 matrix from a single neutral white/gray reference
    /// linear flash delta (`ΔR, ΔG, ΔB`), neutralizing fixed Torch LED chromaticity bias into CIE XYZ (D65).
    /// Exposure-scale invariant: scaling `(R, G, B)` by any positive `k` maps neutral reflectors to `a*=0, b*=0`.
    public func calibrateFromWhiteReference(
        deltaR: Double,
        deltaG: Double,
        deltaB: Double,
        illuminationMode: IlluminationMode = .torchPulse,
        lightingEnvId: String? = nil
    ) throws -> ColorCalibrationProfile {
        guard deltaR > 1e-4, deltaG > 1e-4, deltaB > 1e-4 else {
            throw ColorCalibrationError.insufficientWhiteReferenceSignal
        }

        let yRef = 0.2126 * deltaR + 0.7152 * deltaG + 0.0722 * deltaB
        guard yRef > 1e-4 else {
            throw ColorCalibrationError.insufficientWhiteReferenceSignal
        }

        let gains = [yRef / deltaR, yRef / deltaG, yRef / deltaB]
        let srgbToXYZ: [[Double]] = [
            [0.4124564, 0.3575761, 0.1804375],
            [0.2126729, 0.7151522, 0.0721750],
            [0.0193339, 0.1191920, 0.9503041]
        ]

        let matrixRows = (0..<3).map { row in
            (0..<3).map { col in
                srgbToXYZ[row][col] * gains[col]
            }
        }

        let profile = ColorCalibrationProfile(
            illuminationMode: illuminationMode,
            lightingEnvId: lightingEnvId,
            modelType: .whiteReference1Point,
            matrixRows: matrixRows,
            ridgeLambda: 0.0,
            trainMeanDeltaE00: 0.0,
            trainMaxDeltaE00: 0.0,
            looMeanDeltaE00: 0.0,
            looP95DeltaE00: 0.0,
            looMaxDeltaE00: 0.0,
            grayLinearityR2: 1.0
        )

        // Verify residual neutral error on the reference itself
        let measuredLab = profile.applyToLab(linearR: deltaR, linearG: deltaG, linearB: deltaB)
        let targetLab = colorimetry.xyzToLab(
            CIEXYZ(x: CIEXYZ.d65White.x * yRef, y: CIEXYZ.d65White.y * yRef, z: CIEXYZ.d65White.z * yRef),
            white: .d65White
        )
        let residual = round4(colorimetry.deltaE2000(measuredLab, targetLab))

        return ColorCalibrationProfile(
            profileId: profile.profileId,
            createdAt: profile.createdAt,
            illuminationMode: illuminationMode,
            lightingEnvId: lightingEnvId,
            modelType: .whiteReference1Point,
            matrixRows: matrixRows,
            ridgeLambda: 0.0,
            trainMeanDeltaE00: residual,
            trainMaxDeltaE00: residual,
            looMeanDeltaE00: residual,
            looP95DeltaE00: residual,
            looMaxDeltaE00: residual,
            grayLinearityR2: 1.0
        )
    }

    /// Solves `(Phi^T Phi + lambda * I) W = Phi^T Y` for 3 target channels (X, Y, Z).
    private func fitRidgeMatrix(
        phi: [[Double]],
        targets: [CIEXYZ],
        lambda: Double
    ) throws -> [[Double]] {
        guard let d = phi.first?.count, d > 0 else {
            throw ColorCalibrationError.invalidMatrixDimensions
        }
        let n = phi.count

        // Build normal matrix A = Phi^T Phi + lambda * I (d x d)
        var a = Array(repeating: Array(repeating: 0.0, count: d), count: d)
        var b = Array(repeating: Array(repeating: 0.0, count: 3), count: d)

        for i in 0..<n {
            let row = phi[i]
            let t = [targets[i].x, targets[i].y, targets[i].z]
            for j in 0..<d {
                let rj = row[j]
                b[j][0] += rj * t[0]
                b[j][1] += rj * t[1]
                b[j][2] += rj * t[2]
                for k in 0..<d {
                    a[j][k] += rj * row[k]
                }
            }
        }
        for j in 0..<d {
            a[j][j] += max(0.0, lambda)
        }

        // Solve A * W = B (W is d x 3) via Gaussian elimination with partial pivoting
        let w = try solveLinearSystem(a: a, b: b)

        // Transpose W (d x 3) into matrixRows (3 x d)
        var rows = Array(repeating: Array(repeating: 0.0, count: d), count: 3)
        for ch in 0..<3 {
            for col in 0..<d {
                rows[ch][col] = w[col][ch]
            }
        }
        return rows
    }

    private func solveLinearSystem(a: [[Double]], b: [[Double]]) throws -> [[Double]] {
        let n = a.count
        let m = b[0].count
        var mat = a
        var rhs = b

        for col in 0..<n {
            var pivotRow = col
            var maxAbs = abs(mat[col][col])
            for r in (col + 1)..<n {
                let v = abs(mat[r][col])
                if v > maxAbs {
                    maxAbs = v
                    pivotRow = r
                }
            }
            guard maxAbs > 1e-12 else {
                throw ColorCalibrationError.singularMatrix
            }
            if pivotRow != col {
                mat.swapAt(col, pivotRow)
                rhs.swapAt(col, pivotRow)
            }

            let pivot = mat[col][col]
            for k in col..<n {
                mat[col][k] /= pivot
            }
            for c in 0..<m {
                rhs[col][c] /= pivot
            }

            for r in 0..<n where r != col {
                let factor = mat[r][col]
                if abs(factor) < 1e-15 { continue }
                for k in col..<n {
                    mat[r][k] -= factor * mat[col][k]
                }
                for c in 0..<m {
                    rhs[r][c] -= factor * rhs[col][c]
                }
            }
        }
        return rhs
    }

    private func multiply(matrixRows: [[Double]], vector: [Double]) -> CIEXYZ {
        var out = [0.0, 0.0, 0.0]
        for r in 0..<3 {
            var sum = 0.0
            for c in 0..<vector.count {
                sum += matrixRows[r][c] * vector[c]
            }
            out[r] = max(0.0, sum)
        }
        return CIEXYZ(x: out[0], y: out[1], z: out[2])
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

    private func round4(_ v: Double) -> Double {
        guard v.isFinite else { return 0.0 }
        return (v * 10_000.0).rounded() / 10_000.0
    }
}
