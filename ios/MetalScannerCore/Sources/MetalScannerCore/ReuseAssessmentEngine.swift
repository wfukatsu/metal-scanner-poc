import Foundation

// MARK: - Reuse Assessment & 2D Nesting Engine (Phase 5 / P2, REU-01..REU-07, AT-18)

public struct CADPartRequirement: Codable, Equatable, Sendable {
    public let partName: String
    public let requiredMaterialClass: MaterialClass?
    public let requiredThicknessMM: Double?
    public let thicknessToleranceMM: Double
    public let contour: CADPartContour

    public init(
        partName: String,
        requiredMaterialClass: MaterialClass? = nil,
        requiredThicknessMM: Double? = nil,
        thicknessToleranceMM: Double = 0.2,
        contour: CADPartContour
    ) {
        self.partName = partName
        self.requiredMaterialClass = requiredMaterialClass
        self.requiredThicknessMM = requiredThicknessMM
        self.thicknessToleranceMM = max(0.0, thicknessToleranceMM)
        self.contour = contour
    }
}

public struct ReuseNestingConstraints: Codable, Equatable, Sendable {
    /// Cutting kerf width between adjacent parts (mm).
    public var kerfWidthMM: Double
    /// Margin from outer remnant edges and internal holes (mm).
    public var edgeMarginMM: Double
    /// Extra safety margin for measurement uncertainty (REU-07, mm).
    public var safetyUncertaintyMarginMM: Double
    /// Allowed rotation angles in degrees (e.g. [0], [0, 90], [0, 90, 180, 270]).
    public var allowedRotationsDeg: [Double]
    /// Search step in mm (auto-bounded for predictable runtime).
    public var searchStepMM: Double
    /// Maximum number of placements to search.
    public var maxCandidateCount: Int

    public init(
        kerfWidthMM: Double = 3.0,
        edgeMarginMM: Double = 5.0,
        safetyUncertaintyMarginMM: Double = 5.0,
        allowedRotationsDeg: [Double] = [0.0, 90.0],
        searchStepMM: Double = 20.0,
        maxCandidateCount: Int = 50
    ) {
        self.kerfWidthMM = max(0.0, kerfWidthMM)
        self.edgeMarginMM = max(0.0, edgeMarginMM)
        self.safetyUncertaintyMarginMM = max(0.0, safetyUncertaintyMarginMM)
        self.allowedRotationsDeg = allowedRotationsDeg.isEmpty ? [0.0] : allowedRotationsDeg
        self.searchStepMM = max(2.0, searchStepMM)
        self.maxCandidateCount = max(1, maxCandidateCount)
    }

    enum CodingKeys: String, CodingKey {
        case kerfWidthMM = "kerf_width_mm"
        case edgeMarginMM = "edge_margin_mm"
        case safetyUncertaintyMarginMM = "safety_uncertainty_margin_mm"
        case allowedRotationsDeg = "allowed_rotations_deg"
        case searchStepMM = "search_step_mm"
        case maxCandidateCount = "max_candidate_count"
    }
}

public enum ReuseCompatibilityStatus: String, Codable, Equatable, Sendable {
    case compatible
    case incompatible
    case requiresUserConfirmation = "requires_user_confirmation"

    public var displayNameJa: String {
        switch self {
        case .compatible: return "条件適合"
        case .incompatible: return "条件不適合"
        case .requiresUserConfirmation: return "要確認（未確定条件あり）"
        }
    }
}

public enum ReuseUserDecision: String, Codable, Equatable, Sendable {
    case pendingReview = "pending_review"
    case accepted
    case rejected

    public var displayNameJa: String {
        switch self {
        case .pendingReview: return "確認待ち"
        case .accepted: return "採用候補として承認"
        case .rejected: return "見送り"
        }
    }
}

public struct PartPlacementCandidate: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let index: Int
    public let originMM: Point2D
    public let rotationDeg: Double
    public let placedOuterPolygonMM: Polygon2D
    public let placedHolesMM: [Polygon2D]

    public init(
        id: String = UUID().uuidString.lowercased(),
        index: Int,
        originMM: Point2D,
        rotationDeg: Double,
        placedOuterPolygonMM: Polygon2D,
        placedHolesMM: [Polygon2D] = []
    ) {
        self.id = id
        self.index = index
        self.originMM = originMM
        self.rotationDeg = rotationDeg
        self.placedOuterPolygonMM = placedOuterPolygonMM
        self.placedHolesMM = placedHolesMM
    }
}

public struct ReuseAssessmentRecord: Codable, Equatable, Sendable, Identifiable {
    public let assessmentId: String
    public let schemaVersion: String
    public let timestamp: Date
    public let mode: ScannerMode
    public let remnantMeasurementId: String
    public let remnantSchemaVersion: String
    public let cadFileName: String
    public let cadFormat: CADFormat
    public let partName: String
    public let partNetAreaM2: Double
    public let usableRemnantAreaM2: Double
    public let compatibilityStatus: ReuseCompatibilityStatus
    public let compatibilityNotes: [String]
    public let constraints: ReuseNestingConstraints
    public let placements: [PartPlacementCandidate]
    /// Explicitly named candidate count (heuristic search, not guaranteed global optimum, Req 7).
    public let candidateCount: Int
    public let utilizationPercent: Double
    public let unplacedReasons: [String]
    public let physicalInspectionRequired: Bool
    public var userDecision: ReuseUserDecision
    public var userNote: String?
    public let disclaimer: String

    public var id: String { assessmentId }

    public init(
        assessmentId: String = UUID().uuidString.lowercased(),
        schemaVersion: String = MetalScannerConstants.schemaVersionV2,
        timestamp: Date = Date(),
        mode: ScannerMode = .reuse,
        remnantMeasurementId: String,
        remnantSchemaVersion: String,
        cadFileName: String,
        cadFormat: CADFormat,
        partName: String,
        partNetAreaM2: Double,
        usableRemnantAreaM2: Double,
        compatibilityStatus: ReuseCompatibilityStatus,
        compatibilityNotes: [String],
        constraints: ReuseNestingConstraints,
        placements: [PartPlacementCandidate],
        utilizationPercent: Double,
        unplacedReasons: [String],
        physicalInspectionRequired: Bool = true,
        userDecision: ReuseUserDecision = .pendingReview,
        userNote: String? = nil,
        disclaimer: String = MetalScannerConstants.reuseDisclaimerText
    ) {
        self.assessmentId = assessmentId
        self.schemaVersion = schemaVersion
        self.timestamp = timestamp
        self.mode = mode
        self.remnantMeasurementId = remnantMeasurementId
        self.remnantSchemaVersion = remnantSchemaVersion
        self.cadFileName = cadFileName
        self.cadFormat = cadFormat
        self.partName = partName
        self.partNetAreaM2 = partNetAreaM2
        self.usableRemnantAreaM2 = usableRemnantAreaM2
        self.compatibilityStatus = compatibilityStatus
        self.compatibilityNotes = compatibilityNotes
        self.constraints = constraints
        self.placements = placements
        self.candidateCount = placements.count
        self.utilizationPercent = utilizationPercent
        self.unplacedReasons = unplacedReasons
        self.physicalInspectionRequired = physicalInspectionRequired
        self.userDecision = userDecision
        self.userNote = userNote
        self.disclaimer = disclaimer
    }

    enum CodingKeys: String, CodingKey {
        case assessmentId = "assessment_id"
        case schemaVersion = "schema_version"
        case timestamp
        case mode
        case remnantMeasurementId = "remnant_measurement_id"
        case remnantSchemaVersion = "remnant_schema_version"
        case cadFileName = "cad_file_name"
        case cadFormat = "cad_format"
        case partName = "part_name"
        case partNetAreaM2 = "part_net_area_m2"
        case usableRemnantAreaM2 = "usable_remnant_area_m2"
        case compatibilityStatus = "compatibility_status"
        case compatibilityNotes = "compatibility_notes"
        case constraints
        case placements
        case candidateCount = "candidate_count"
        case utilizationPercent = "utilization_percent"
        case unplacedReasons = "unplaced_reasons"
        case physicalInspectionRequired = "physical_inspection_required"
        case userDecision = "user_decision"
        case userNote = "user_note"
        case disclaimer
    }
}

public struct ReuseAssessmentEngine: Sendable {
    public init() {}

    /// Evaluates material/thickness compatibility and runs deterministic 2D placement search
    /// honoring outer boundary, internal holes, kerf width, edge margin, safety margin, and rotation rules (REU-01..07, AT-18).
    public func assess(
        remnant: RemainingQuantityRecord,
        part: CADPartRequirement,
        constraints: ReuseNestingConstraints,
        at date: Date = Date()
    ) -> ReuseAssessmentRecord {
        let (compatStatus, compatNotes) = checkCompatibility(remnant: remnant, part: part)

        guard let contourGeo = remnant.contourGeometry else {
            return ReuseAssessmentRecord(
                timestamp: date,
                remnantMeasurementId: remnant.measurementId,
                remnantSchemaVersion: remnant.schemaVersion,
                cadFileName: part.contour.name,
                cadFormat: part.contour.format,
                partName: part.partName,
                partNetAreaM2: part.contour.netAreaM2,
                usableRemnantAreaM2: remnant.areaM2 ?? 0.0,
                compatibilityStatus: compatStatus,
                compatibilityNotes: compatNotes,
                constraints: constraints,
                placements: [],
                utilizationPercent: 0.0,
                unplacedReasons: ["端材の2D残存輪郭データがありません。鋼板・端材を校正済みで計測してください。"]
            )
        }

        let outerPoly = Polygon2D(points: contourGeo.outerContour).normalizedCCW()
        let holes = contourGeo.holes.map { Polygon2D(points: $0).normalizedCCW() }.filter(\.isValidPolygon)
        let usableAreaMM2 = max(0.0, outerPoly.area() - holes.reduce(0.0) { $0 + $1.area() })
        let usableAreaM2 = usableAreaMM2 * 1e-6

        if compatStatus == .incompatible {
            return ReuseAssessmentRecord(
                timestamp: date,
                remnantMeasurementId: remnant.measurementId,
                remnantSchemaVersion: remnant.schemaVersion,
                cadFileName: part.contour.name,
                cadFormat: part.contour.format,
                partName: part.partName,
                partNetAreaM2: part.contour.netAreaM2,
                usableRemnantAreaM2: usableAreaM2,
                compatibilityStatus: compatStatus,
                compatibilityNotes: compatNotes,
                constraints: constraints,
                placements: [],
                utilizationPercent: 0.0,
                unplacedReasons: compatNotes
            )
        }

        guard outerPoly.isValidPolygon && !outerPoly.hasSelfIntersection(),
              part.contour.outerContourMM.isValidPolygon && !part.contour.outerContourMM.hasSelfIntersection() else {
            return ReuseAssessmentRecord(
                timestamp: date,
                remnantMeasurementId: remnant.measurementId,
                remnantSchemaVersion: remnant.schemaVersion,
                cadFileName: part.contour.name,
                cadFormat: part.contour.format,
                partName: part.partName,
                partNetAreaM2: part.contour.netAreaM2,
                usableRemnantAreaM2: usableAreaM2,
                compatibilityStatus: compatStatus,
                compatibilityNotes: compatNotes,
                constraints: constraints,
                placements: [],
                utilizationPercent: 0.0,
                unplacedReasons: ["端材またはCAD部材の輪郭形状が不正（自己交差または面積ゼロ）です。"]
            )
        }

        let effectiveEdgeClearance = constraints.edgeMarginMM + constraints.safetyUncertaintyMarginMM
        let effectiveHoleClearance = constraints.edgeMarginMM + constraints.safetyUncertaintyMarginMM
        let effectivePartClearance = constraints.kerfWidthMM

        let bbRemnant = outerPoly.boundingBox()
        // Adapt grid step so search stays fast even on large plates while honoring user step
        let autoMinStep = max(bbRemnant.width, bbRemnant.height) / 55.0
        let step = max(constraints.searchStepMM, autoMinStep)

        // Precompute normalized rotated part templates
        struct RotatedTemplate {
            let angleDeg: Double
            let outer: Polygon2D
            let holes: [Polygon2D]
            let width: Double
            let height: Double
        }

        let templates: [RotatedTemplate] = constraints.allowedRotationsDeg.map { angle in
            let rotOuterRaw = part.contour.outerContourMM.rotated(degrees: angle)
            let bb = rotOuterRaw.boundingBox()
            let normOuter = rotOuterRaw.translated(dx: -bb.minX, dy: -bb.minY)
            let normHoles = part.contour.holesMM.map {
                $0.rotated(degrees: angle).translated(dx: -bb.minX, dy: -bb.minY)
            }
            return RotatedTemplate(
                angleDeg: angle,
                outer: normOuter,
                holes: normHoles,
                width: bb.width,
                height: bb.height
            )
        }

        var placements: [PartPlacementCandidate] = []
        var sawHoleCollision = false
        var sawBoundaryFailure = false

        let startY = bbRemnant.minY + effectiveEdgeClearance
        let endY = bbRemnant.maxY - effectiveEdgeClearance
        let startX = bbRemnant.minX + effectiveEdgeClearance
        let endX = bbRemnant.maxX - effectiveEdgeClearance

        var y = startY
        while y <= endY && placements.count < constraints.maxCandidateCount {
            var x = startX
            while x <= endX && placements.count < constraints.maxCandidateCount {
                var placedHere = false
                for tpl in templates {
                    if x + tpl.width > endX + 1e-6 || y + tpl.height > endY + 1e-6 {
                        sawBoundaryFailure = true
                        continue
                    }
                    let candidateOuter = tpl.outer.translated(dx: x, dy: y)

                    // 1. Must lie strictly inside outer remnant boundary with edge + safety margin
                    guard outerPoly.strictlyContains(candidateOuter, clearance: effectiveEdgeClearance) else {
                        sawBoundaryFailure = true
                        continue
                    }

                    // 2. Must not overlap or violate clearance with any hole in the remnant
                    var hitsHole = false
                    for hole in holes {
                        if candidateOuter.overlapsOrViolatesClearance(with: hole, minClearance: effectiveHoleClearance) {
                            hitsHole = true
                            sawHoleCollision = true
                            break
                        }
                    }
                    if hitsHole { continue }

                    // 3. Must not overlap or violate kerf width with any previously placed part
                    var hitsPlaced = false
                    for existing in placements {
                        if candidateOuter.overlapsOrViolatesClearance(
                            with: existing.placedOuterPolygonMM,
                            minClearance: effectivePartClearance
                        ) {
                            hitsPlaced = true
                            break
                        }
                    }
                    if hitsPlaced { continue }

                    let placedHoles = tpl.holes.map { $0.translated(dx: x, dy: y) }
                    placements.append(PartPlacementCandidate(
                        index: placements.count + 1,
                        originMM: Point2D(x: x, y: y),
                        rotationDeg: tpl.angleDeg,
                        placedOuterPolygonMM: candidateOuter,
                        placedHolesMM: placedHoles
                    ))
                    placedHere = true
                    break
                }
                x += placedHere ? max(step, 1.0) : step
            }
            y += step
        }

        let placedAreaMM2 = Double(placements.count) * part.contour.netAreaMM2
        let utilization = usableAreaMM2 > 0 ? min(100.0, (placedAreaMM2 / usableAreaMM2) * 100.0) : 0.0

        var unplacedReasons: [String] = []
        if placements.isEmpty {
            if sawHoleCollision {
                unplacedReasons.append("端材内の穴または穴周辺余白と干渉し配置できませんでした。")
            }
            if sawBoundaryFailure || unplacedReasons.isEmpty {
                unplacedReasons.append("端材の外周寸法（縁余白・安全余裕・許容回転角を考慮後）に部材が収まりませんでした。")
            }
        }

        let needsInspection = true // Req 7 & REU-07: always require physical verification before cutting
        return ReuseAssessmentRecord(
            timestamp: date,
            remnantMeasurementId: remnant.measurementId,
            remnantSchemaVersion: remnant.schemaVersion,
            cadFileName: part.contour.name,
            cadFormat: part.contour.format,
            partName: part.partName,
            partNetAreaM2: part.contour.netAreaM2,
            usableRemnantAreaM2: usableAreaM2,
            compatibilityStatus: compatStatus,
            compatibilityNotes: compatNotes,
            constraints: constraints,
            placements: placements,
            utilizationPercent: (utilization * 10.0).rounded() / 10.0,
            unplacedReasons: unplacedReasons,
            physicalInspectionRequired: needsInspection
        )
    }

    /// Validates material class and plate thickness compatibility (REU-03).
    /// Never auto-confirms compatibility when required conditions are unknown or unconfirmed.
    public func checkCompatibility(
        remnant: RemainingQuantityRecord,
        part: CADPartRequirement
    ) -> (ReuseCompatibilityStatus, [String]) {
        var incompatibleReasons: [String] = []
        var confirmReasons: [String] = []

        if let reqMat = part.requiredMaterialClass, reqMat != .unknown {
            if let remMat = remnant.materialClass, remMat != .unknown {
                if remMat != reqMat {
                    incompatibleReasons.append("材質不一致（端材: \(remMat.displayNameJa) / 要求: \(reqMat.displayNameJa)）")
                } else if remnant.materialConfirmationStatus != .confirmed {
                    confirmReasons.append("端材の材質（\(remMat.displayNameJa)）が未確認状態です。現物・材料証明で確認してください。")
                }
            } else {
                confirmReasons.append("端材の材質が不明のため適合確定できません。材質を確認してください。")
            }
        }

        if let reqT = part.requiredThicknessMM {
            if let remT = remnant.dimensions.thicknessMM {
                if abs(remT - reqT) > part.thicknessToleranceMM + 1e-6 {
                    incompatibleReasons.append(
                        String(format: "板厚不一致（端材: %.2f mm / 要求: %.2f mm ±%.2f mm）", remT, reqT, part.thicknessToleranceMM)
                    )
                }
            } else {
                confirmReasons.append("端材の板厚が未入力のため適合確定できません。板厚を実測確認してください。")
            }
        }

        if remnant.status != .estimated {
            confirmReasons.append("端材の計測状態が「\(remnant.status.displayNameJa)」です。寸法の現物確認が必要です。")
        }

        if !incompatibleReasons.isEmpty {
            return (.incompatible, incompatibleReasons)
        }
        if !confirmReasons.isEmpty {
            return (.requiresUserConfirmation, confirmReasons)
        }
        return (.compatible, ["材質・板厚条件は要求仕様と一致しています（加工前の現物確認は必要です）。"])
    }
}
