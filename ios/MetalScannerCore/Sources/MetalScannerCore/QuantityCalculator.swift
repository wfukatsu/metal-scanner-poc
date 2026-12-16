import Foundation

// MARK: - SI-Unit Remaining Quantity Calculator (Req 6.3, QTY-05..QTY-11, AT-12, AT-13, AT-16)

public enum QuantityCalculationError: Error, Equatable, Sendable, LocalizedError {
    case nonPositiveDimension(field: String)
    case invalidContour(reason: String)
    case innerDiameterNotLessThanOuter
    case coreDiameterNotLessThanOuter
    case invalidFillFactor
    case invalidBulkDensityRange
    case invalidCount

    public var errorDescription: String? {
        switch self {
        case .nonPositiveDimension(let field):
            return "「\(field)」には 0 より大きい値を入力してください。"
        case .invalidContour(let reason):
            return "輪郭形状が不正です: \(reason)"
        case .innerDiameterNotLessThanOuter:
            return "内径（または2×肉厚）は外径より小さい必要があります。"
        case .coreDiameterNotLessThanOuter:
            return "巻芯外径はコイル外径より小さい必要があります。"
        case .invalidFillFactor:
            return "充填率は 0 より大きく 1 以下の範囲で指定してください。"
        case .invalidBulkDensityRange:
            return "かさ密度の下限は 0 より大きく、上限以下である必要があります。"
        case .invalidCount:
            return "本数は 1 以上の整数を指定してください。"
        }
    }
}

public struct SteelPlateCalculationResult: Equatable, Sendable {
    public let outerAreaM2: Double
    public let holesAreaM2: Double
    public let netAreaM2: Double
    public let boundingWidthMM: Double?
    public let boundingHeightMM: Double?
    /// `nil` if thickness or density is missing (AT-12: never fabricate confirmed weight).
    public let estimatedWeightKg: Double?
    /// `nil` if originalAreaM2 is missing (QTY-07).
    public let remainingRatioPercent: Double?
    public let status: MeasurementStatus
    public let missingInputs: [String]
    public let warnings: [String]
}

public struct SectionSteelCalculationResult: Equatable, Sendable {
    public let count: Int
    public let totalLengthM: Double
    public let estimatedWeightKg: Double?
    public let status: MeasurementStatus
    public let missingInputs: [String]
}

public struct RoundBarCalculationResult: Equatable, Sendable {
    public let count: Int
    public let totalLengthM: Double
    public let volumeM3: Double
    public let estimatedWeightKg: Double?
    public let status: MeasurementStatus
    public let missingInputs: [String]
}

public struct PipeCalculationResult: Equatable, Sendable {
    public let count: Int
    public let totalLengthM: Double
    public let resolvedInnerDiameterMM: Double
    public let volumeM3: Double
    public let estimatedWeightKg: Double?
    public let status: MeasurementStatus
    public let missingInputs: [String]
}

public struct MetalCoilCalculationResult: Equatable, Sendable {
    public let volumeM3: Double
    public let unrolledLengthM: Double?
    public let estimatedWeightKg: Double?
    public let status: MeasurementStatus
    public let missingInputs: [String]
}

public struct MetalScrapCalculationResult: Equatable, Sendable {
    public let bulkVolumeM3: Double
    public let weightRangeMinKg: Double
    public let weightRangeMaxKg: Double
    public let status: MeasurementStatus
}

/// Pure SI-unit calculator. Internal math strictly uses m, m², m³, kg, kg/m³.
/// Rounding happens ONLY in display formatting helpers (Req 6.3).
public struct QuantityCalculator: Sendable {
    public init() {}

    // MARK: - Steel Plate / Remnant (P0, AT-12, AT-13)

    public func calculateSteelPlate(
        outerContourMM: Polygon2D,
        holesMM: [Polygon2D] = [],
        thicknessMM: Double?,
        densityKgPerM3: Double?,
        originalAreaM2: Double? = nil,
        isCalibrated: Bool = true
    ) throws -> SteelPlateCalculationResult {
        guard isCalibrated else {
            return SteelPlateCalculationResult(
                outerAreaM2: 0,
                holesAreaM2: 0,
                netAreaM2: 0,
                boundingWidthMM: nil,
                boundingHeightMM: nil,
                estimatedWeightKg: nil,
                remainingRatioPercent: nil,
                status: .unmeasurable,
                missingInputs: ["寸法基準スケール（未校正）"],
                warnings: ["基準マーカーまたは基準寸法が未設定のため実寸面積・重量を確定できません。"]
            )
        }

        guard outerContourMM.isValidPolygon else {
            throw QuantityCalculationError.invalidContour(reason: "外周は3頂点以上の有効な閉輪郭である必要があります。")
        }
        if outerContourMM.hasSelfIntersection() {
            throw QuantityCalculationError.invalidContour(reason: "外周輪郭が自己交差しています。")
        }

        let outerAreaMM2 = outerContourMM.area()
        var holesAreaMM2 = 0.0
        var warnings: [String] = []
        for (idx, hole) in holesMM.enumerated() {
            guard hole.isValidPolygon else {
                throw QuantityCalculationError.invalidContour(reason: "穴 #\(idx + 1) が有効な閉輪郭ではありません。")
            }
            if hole.hasSelfIntersection() {
                throw QuantityCalculationError.invalidContour(reason: "穴 #\(idx + 1) が自己交差しています。")
            }
            let holeArea = hole.area()
            if !outerContourMM.contains(hole.centroid()) {
                warnings.append("穴 #\(idx + 1) の重心が外周輪郭外にあります。輪郭補正を確認してください。")
            }
            holesAreaMM2 += holeArea
        }

        guard holesAreaMM2 < outerAreaMM2 else {
            throw QuantityCalculationError.invalidContour(reason: "穴面積の合計が外周面積以上になっています。")
        }

        // Convert mm² -> m² (1 m² = 1,000,000 mm²)
        let outerAreaM2 = outerAreaMM2 * 1e-6
        let holesAreaM2 = holesAreaMM2 * 1e-6
        let netAreaM2 = outerAreaM2 - holesAreaM2
        let bb = outerContourMM.boundingBox()

        let base = try calculateSteelPlateFromArea(
            areaM2: netAreaM2,
            thicknessMM: thicknessMM,
            densityKgPerM3: densityKgPerM3,
            originalAreaM2: originalAreaM2,
            isCalibrated: true
        )

        return SteelPlateCalculationResult(
            outerAreaM2: outerAreaM2,
            holesAreaM2: holesAreaM2,
            netAreaM2: netAreaM2,
            boundingWidthMM: bb.width,
            boundingHeightMM: bb.height,
            estimatedWeightKg: base.estimatedWeightKg,
            remainingRatioPercent: base.remainingRatioPercent,
            status: base.status,
            missingInputs: base.missingInputs,
            warnings: warnings + base.warnings
        )
    }

    public func calculateSteelPlateFromArea(
        areaM2: Double?,
        thicknessMM: Double?,
        densityKgPerM3: Double?,
        originalAreaM2: Double? = nil,
        isCalibrated: Bool = true
    ) throws -> SteelPlateCalculationResult {
        var missing: [String] = []
        var warnings: [String] = []

        if !isCalibrated || areaM2 == nil {
            missing.append("基準寸法・残存面積")
        }
        if let area = areaM2, area <= 0 {
            throw QuantityCalculationError.nonPositiveDimension(field: "残存面積")
        }
        if let t = thicknessMM, t <= 0 {
            throw QuantityCalculationError.nonPositiveDimension(field: "板厚")
        }
        if let rho = densityKgPerM3, rho <= 0 {
            throw QuantityCalculationError.nonPositiveDimension(field: "密度")
        }
        if let orig = originalAreaM2, orig <= 0 {
            throw QuantityCalculationError.nonPositiveDimension(field: "元材料面積")
        }

        if thicknessMM == nil { missing.append("板厚") }
        if densityKgPerM3 == nil { missing.append("材質・密度") }

        guard isCalibrated, let area = areaM2 else {
            return SteelPlateCalculationResult(
                outerAreaM2: 0,
                holesAreaM2: 0,
                netAreaM2: 0,
                boundingWidthMM: nil,
                boundingHeightMM: nil,
                estimatedWeightKg: nil,
                remainingRatioPercent: nil,
                status: .unmeasurable,
                missingInputs: missing,
                warnings: ["基準寸法が不足しているため実寸面積・重量を算出できません。"]
            )
        }

        var weightKg: Double? = nil
        if let tMM = thicknessMM, let rho = densityKgPerM3 {
            let tMeters = tMM * 1e-3
            weightKg = area * tMeters * rho
        }

        var ratioPercent: Double? = nil
        if let orig = originalAreaM2 {
            ratioPercent = (area / orig) * 100.0
            if area > orig {
                warnings.append("残存面積が元材料面積を超えています（入力条件を確認してください）。")
            }
        }

        let status: MeasurementStatus = (weightKg != nil) ? .estimated : .unconfirmed
        return SteelPlateCalculationResult(
            outerAreaM2: area,
            holesAreaM2: 0.0,
            netAreaM2: area,
            boundingWidthMM: nil,
            boundingHeightMM: nil,
            estimatedWeightKg: weightKg,
            remainingRatioPercent: ratioPercent,
            status: status,
            missingInputs: missing,
            warnings: warnings
        )
    }

    // MARK: - Section Steel / H-Beam (P1, AT-16)

    public func calculateSectionSteel(
        lengthsM: [Double],
        unitWeightKgPerM: Double?
    ) throws -> SectionSteelCalculationResult {
        guard !lengthsM.isEmpty else {
            throw QuantityCalculationError.invalidCount
        }
        for len in lengthsM {
            guard len > 0 else {
                throw QuantityCalculationError.nonPositiveDimension(field: "長さ")
            }
        }
        if let uw = unitWeightKgPerM, uw <= 0 {
            throw QuantityCalculationError.nonPositiveDimension(field: "規格単位重量")
        }

        let totalLength = lengthsM.reduce(0.0, +)
        if let uw = unitWeightKgPerM {
            let weight = lengthsM.reduce(0.0) { $0 + ($1 * uw) }
            return SectionSteelCalculationResult(
                count: lengthsM.count,
                totalLengthM: totalLength,
                estimatedWeightKg: weight,
                status: .estimated,
                missingInputs: []
            )
        } else {
            return SectionSteelCalculationResult(
                count: lengthsM.count,
                totalLengthM: totalLength,
                estimatedWeightKg: nil,
                status: .unconfirmed,
                missingInputs: ["規格単位重量 (kg/m)"]
            )
        }
    }

    public func calculateSectionSteel(
        lengthM: Double,
        count: Int,
        unitWeightKgPerM: Double?
    ) throws -> SectionSteelCalculationResult {
        guard count > 0 else { throw QuantityCalculationError.invalidCount }
        return try calculateSectionSteel(
            lengthsM: Array(repeating: lengthM, count: count),
            unitWeightKgPerM: unitWeightKgPerM
        )
    }

    // MARK: - Round Bar (P1, AT-16)

    public func calculateRoundBar(
        diameterMM: Double,
        lengthsM: [Double],
        densityKgPerM3: Double?
    ) throws -> RoundBarCalculationResult {
        guard diameterMM > 0 else {
            throw QuantityCalculationError.nonPositiveDimension(field: "直径")
        }
        guard !lengthsM.isEmpty else {
            throw QuantityCalculationError.invalidCount
        }
        for len in lengthsM {
            guard len > 0 else {
                throw QuantityCalculationError.nonPositiveDimension(field: "長さ")
            }
        }
        if let rho = densityKgPerM3, rho <= 0 {
            throw QuantityCalculationError.nonPositiveDimension(field: "密度")
        }

        let dM = diameterMM * 1e-3
        let crossSectionM2 = (.pi * dM * dM) / 4.0
        let totalLength = lengthsM.reduce(0.0, +)
        let volumeM3 = lengthsM.reduce(0.0) { $0 + (crossSectionM2 * $1) }

        if let rho = densityKgPerM3 {
            return RoundBarCalculationResult(
                count: lengthsM.count,
                totalLengthM: totalLength,
                volumeM3: volumeM3,
                estimatedWeightKg: volumeM3 * rho,
                status: .estimated,
                missingInputs: []
            )
        } else {
            return RoundBarCalculationResult(
                count: lengthsM.count,
                totalLengthM: totalLength,
                volumeM3: volumeM3,
                estimatedWeightKg: nil,
                status: .unconfirmed,
                missingInputs: ["材質・密度"]
            )
        }
    }

    // MARK: - Pipe (P1, AT-16)

    public func calculatePipe(
        outerDiameterMM: Double,
        innerDiameterMM: Double? = nil,
        wallThicknessMM: Double? = nil,
        lengthsM: [Double],
        densityKgPerM3: Double?
    ) throws -> PipeCalculationResult {
        guard outerDiameterMM > 0 else {
            throw QuantityCalculationError.nonPositiveDimension(field: "外径")
        }
        guard !lengthsM.isEmpty else {
            throw QuantityCalculationError.invalidCount
        }
        for len in lengthsM {
            guard len > 0 else {
                throw QuantityCalculationError.nonPositiveDimension(field: "長さ")
            }
        }
        if let rho = densityKgPerM3, rho <= 0 {
            throw QuantityCalculationError.nonPositiveDimension(field: "密度")
        }

        let resolvedInnerMM: Double
        if let inner = innerDiameterMM {
            guard inner > 0 else {
                throw QuantityCalculationError.nonPositiveDimension(field: "内径")
            }
            guard inner < outerDiameterMM else {
                throw QuantityCalculationError.innerDiameterNotLessThanOuter
            }
            resolvedInnerMM = inner
        } else if let wall = wallThicknessMM {
            guard wall > 0 else {
                throw QuantityCalculationError.nonPositiveDimension(field: "肉厚")
            }
            let computedInner = outerDiameterMM - (2.0 * wall)
            guard computedInner > 0 else {
                throw QuantityCalculationError.innerDiameterNotLessThanOuter
            }
            resolvedInnerMM = computedInner
        } else {
            throw QuantityCalculationError.nonPositiveDimension(field: "内径または肉厚")
        }

        let outerM = outerDiameterMM * 1e-3
        let innerM = resolvedInnerMM * 1e-3
        let crossSectionM2 = (.pi * (outerM * outerM - innerM * innerM)) / 4.0
        let totalLength = lengthsM.reduce(0.0, +)
        let volumeM3 = lengthsM.reduce(0.0) { $0 + (crossSectionM2 * $1) }

        if let rho = densityKgPerM3 {
            return PipeCalculationResult(
                count: lengthsM.count,
                totalLengthM: totalLength,
                resolvedInnerDiameterMM: resolvedInnerMM,
                volumeM3: volumeM3,
                estimatedWeightKg: volumeM3 * rho,
                status: .estimated,
                missingInputs: []
            )
        } else {
            return PipeCalculationResult(
                count: lengthsM.count,
                totalLengthM: totalLength,
                resolvedInnerDiameterMM: resolvedInnerMM,
                volumeM3: volumeM3,
                estimatedWeightKg: nil,
                status: .unconfirmed,
                missingInputs: ["材質・密度"]
            )
        }
    }

    // MARK: - Metal Coil (P1, QTY-11, AT-16)

    public func calculateMetalCoil(
        outerDiameterMM: Double,
        coreDiameterMM: Double,
        widthMM: Double,
        thicknessMM: Double?,
        fillFactor: Double,
        densityKgPerM3: Double?
    ) throws -> MetalCoilCalculationResult {
        guard outerDiameterMM > 0 else {
            throw QuantityCalculationError.nonPositiveDimension(field: "コイル外径")
        }
        guard coreDiameterMM > 0 else {
            throw QuantityCalculationError.nonPositiveDimension(field: "巻芯外径")
        }
        guard coreDiameterMM < outerDiameterMM else {
            throw QuantityCalculationError.coreDiameterNotLessThanOuter
        }
        guard widthMM > 0 else {
            throw QuantityCalculationError.nonPositiveDimension(field: "幅")
        }
        guard fillFactor > 0.0 && fillFactor <= 1.0 else {
            throw QuantityCalculationError.invalidFillFactor
        }
        if let t = thicknessMM, t <= 0 {
            throw QuantityCalculationError.nonPositiveDimension(field: "板厚")
        }
        if let rho = densityKgPerM3, rho <= 0 {
            throw QuantityCalculationError.nonPositiveDimension(field: "密度")
        }

        let outerM = outerDiameterMM * 1e-3
        let coreM = coreDiameterMM * 1e-3
        let widthM = widthMM * 1e-3

        // V = pi * (D_outer^2 - D_core^2) / 4 * width * fillFactor
        let volumeM3 = (.pi * (outerM * outerM - coreM * coreM) / 4.0) * widthM * fillFactor

        var missing: [String] = []
        var unrolledLengthM: Double? = nil
        if let tMM = thicknessMM {
            let tM = tMM * 1e-3
            unrolledLengthM = volumeM3 / (widthM * tM)
        } else {
            missing.append("板厚（展開長算出に必要）")
        }

        var weightKg: Double? = nil
        if let rho = densityKgPerM3 {
            weightKg = volumeM3 * rho
        } else {
            missing.append("材質・密度")
        }

        return MetalCoilCalculationResult(
            volumeM3: volumeM3,
            unrolledLengthM: unrolledLengthM,
            estimatedWeightKg: weightKg,
            status: (weightKg != nil) ? .estimated : .unconfirmed,
            missingInputs: missing
        )
    }

    // MARK: - Metal Scrap (P2 Exploratory, QTY-14)

    public func calculateMetalScrap(
        bulkVolumeM3: Double,
        bulkDensityMinKgPerM3: Double,
        bulkDensityMaxKgPerM3: Double
    ) throws -> MetalScrapCalculationResult {
        guard bulkVolumeM3 > 0 else {
            throw QuantityCalculationError.nonPositiveDimension(field: "堆積体積")
        }
        guard bulkDensityMinKgPerM3 > 0 && bulkDensityMaxKgPerM3 >= bulkDensityMinKgPerM3 else {
            throw QuantityCalculationError.invalidBulkDensityRange
        }

        return MetalScrapCalculationResult(
            bulkVolumeM3: bulkVolumeM3,
            weightRangeMinKg: bulkVolumeM3 * bulkDensityMinKgPerM3,
            weightRangeMaxKg: bulkVolumeM3 * bulkDensityMaxKgPerM3,
            status: .estimated
        )
    }

    // MARK: - Display Formatting Helpers (Rounding at Presentation Only, Req 6.3)

    public static func formatWeightKg(_ weightKg: Double) -> String {
        String(format: "%.1f kg", weightKg)
    }

    public static func formatRemainingRatioPercent(_ ratio: Double) -> String {
        String(format: "%.1f%%", ratio)
    }

    public static func formatAreaM2(_ areaM2: Double) -> String {
        String(format: "%.3f m²", areaM2)
    }

    public static func formatMillimeters(_ mm: Double) -> String {
        String(format: "%.1f mm", mm)
    }

    public static func formatMeters(_ m: Double) -> String {
        String(format: "%.2f m", m)
    }
}
