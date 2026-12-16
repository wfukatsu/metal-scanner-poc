import Foundation

// MARK: - Material Shapes (Req 2.3, QTY-01)

public enum MaterialShapeType: String, Codable, CaseIterable, Sendable, Identifiable {
    case steelPlate = "steel_plate"
    case sectionSteel = "section_steel"
    case pipe = "pipe"
    case roundBar = "round_bar"
    case metalCoil = "metal_coil"
    case metalScrap = "metal_scrap"

    public var id: String { rawValue }

    public var displayNameJa: String {
        switch self {
        case .steelPlate: return "鋼板・端材"
        case .sectionSteel: return "H形鋼・形鋼"
        case .pipe: return "パイプ"
        case .roundBar: return "丸棒"
        case .metalCoil: return "金属コイル"
        case .metalScrap: return "金属スクラップ"
        }
    }

    public var priorityLabel: String {
        switch self {
        case .steelPlate: return "P0"
        case .sectionSteel, .pipe, .roundBar, .metalCoil: return "P1"
        case .metalScrap: return "P2（探索）"
        }
    }

    public var systemImage: String {
        switch self {
        case .steelPlate: return "rectangle.dashed"
        case .sectionSteel: return "h.square"
        case .pipe: return "circle.circle"
        case .roundBar: return "circle.fill"
        case .metalCoil: return "hurricane"
        case .metalScrap: return "square.stack.3d.up"
        }
    }

    public var captureGuideJa: String {
        switch self {
        case .steelPlate:
            return "寸法基準マーカーを鋼板と同一平面に置き、外周と穴全体が画面内に収まるよう正対に近い角度で撮影してください。"
        case .sectionSteel:
            return "形鋼の規格（単位重量）、長さ、本数を確認してください。隠れた本数や見えない長さは必ず手動確認してください。"
        case .pipe:
            return "全端面が見える角度で撮影して本数候補を取得し、外径・内径（または肉厚）・長さ・隠れた本数を確認してください。"
        case .roundBar:
            return "全端面が見える角度で撮影して本数候補を取得し、直径・長さ・本数を確認してください。"
        case .metalCoil:
            return "外径・巻芯外径・幅・板厚・充填率（0<f≤1）を確認してください。巻芯は体積から除外されます。"
        case .metalScrap:
            return "基準面と堆積範囲を確認し、欠測領域とかさ密度範囲（下限〜上限）を記録して重量範囲を探索推定します。"
        }
    }
}

// MARK: - Input Evidence & Calibration (Req 6.2, 10, COM-06, QTY-06)

public enum InputSourceType: String, Codable, Equatable, Sendable {
    case imageMeasurement = "image_measurement"
    case materialMaster = "material_master"
    case manualInput = "manual_input"
    case identifiedConfirmed = "identified_confirmed"
    case externalAICandidate = "external_ai_candidate"
    case ocrCandidate = "ocr_candidate"
    case arkitDepth = "arkit_depth"

    public var displayNameJa: String {
        switch self {
        case .imageMeasurement: return "画像計測"
        case .materialMaster: return "材料マスター"
        case .manualInput: return "手動入力"
        case .identifiedConfirmed: return "材質識別（確認済引継）"
        case .externalAICandidate: return "外部AI候補"
        case .ocrCandidate: return "OCR候補"
        case .arkitDepth: return "ARKit/LiDAR"
        }
    }
}

public struct InputEvidence: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let field: String
    public let value: String
    public let unit: String?
    public let sourceType: InputSourceType
    public let confirmed: Bool
    public let sourceRef: String?

    public init(
        id: String = UUID().uuidString.lowercased(),
        field: String,
        value: String,
        unit: String? = nil,
        sourceType: InputSourceType,
        confirmed: Bool,
        sourceRef: String? = nil
    ) {
        self.id = id
        self.field = field
        self.value = value
        self.unit = unit
        self.sourceType = sourceType
        self.confirmed = confirmed
        self.sourceRef = sourceRef
    }

    enum CodingKeys: String, CodingKey {
        case id
        case field
        case value
        case unit
        case sourceType = "source_type"
        case confirmed
        case sourceRef = "source_ref"
    }
}

public enum CalibrationMethod: String, Codable, Equatable, Sendable {
    case arucoMarker = "aruco_marker"
    case referenceSquareMarker = "reference_square_marker"
    case knownStandardDimension = "known_standard_dimension"
    case arkitLidar = "arkit_lidar"
    case manualScale = "manual_scale"
    case uncalibrated = "uncalibrated"

    public var displayNameJa: String {
        switch self {
        case .arucoMarker: return "ArUco基準マーカー（同一平面透視補正）"
        case .referenceSquareMarker: return "基準正方形マーカー（同一平面透視補正）"
        case .knownStandardDimension: return "既知規格寸法による代替基準"
        case .arkitLidar: return "ARKit / LiDAR 深度補助"
        case .manualScale: return "手動スケール設定"
        case .uncalibrated: return "未校正（基準寸法なし）"
        }
    }
}

public enum MeasurementStatus: String, Codable, Equatable, Sendable {
    case unconfirmed
    case estimated
    case unmeasurable

    public var displayNameJa: String {
        switch self {
        case .unconfirmed: return "未確認"
        case .estimated: return "概算（一次推定）"
        case .unmeasurable: return "計測不能"
        }
    }
}

// MARK: - Capture Quality Assessment (QTY-04)

public enum CaptureQualityWarningCode: String, Codable, Equatable, Sendable {
    case blurry
    case overexposed
    case strongReflection = "strong_reflection"
    case underexposed
    case outOfFrame = "out_of_frame"
    case markerMissing = "marker_missing"
    case highPerspectiveDistortion = "high_perspective_distortion"
    case missingScaleMetadata = "missing_scale_metadata"
}

public struct CaptureQualityWarning: Codable, Equatable, Sendable, Identifiable {
    public var id: String { code.rawValue }
    public let code: CaptureQualityWarningCode
    public let severity: String // "warning" | "retake_recommended"
    public let messageJa: String

    public init(code: CaptureQualityWarningCode, severity: String, messageJa: String) {
        self.code = code
        self.severity = severity
        self.messageJa = messageJa
    }

    enum CodingKeys: String, CodingKey {
        case code
        case severity
        case messageJa = "message_ja"
    }
}

public struct CaptureQualityReport: Codable, Equatable, Sendable {
    public let blurScore: Double
    public let clippedWhiteRatio: Double
    public let meanLuminance: Double
    public let touchesImageBorder: Bool
    public let markerDetected: Bool
    public let retakeRecommended: Bool
    public let warnings: [CaptureQualityWarning]

    public init(
        blurScore: Double,
        clippedWhiteRatio: Double,
        meanLuminance: Double,
        touchesImageBorder: Bool,
        markerDetected: Bool,
        retakeRecommended: Bool,
        warnings: [CaptureQualityWarning]
    ) {
        self.blurScore = blurScore
        self.clippedWhiteRatio = clippedWhiteRatio
        self.meanLuminance = meanLuminance
        self.touchesImageBorder = touchesImageBorder
        self.markerDetected = markerDetected
        self.retakeRecommended = retakeRecommended
        self.warnings = warnings
    }

    enum CodingKeys: String, CodingKey {
        case blurScore = "blur_score"
        case clippedWhiteRatio = "clipped_white_ratio"
        case meanLuminance = "mean_luminance"
        case touchesImageBorder = "touches_image_border"
        case markerDetected = "marker_detected"
        case retakeRecommended = "retake_recommended"
        case warnings
    }
}

// MARK: - 2D Coordinate Representation (Req 10: mm units, closed loops, explicit origin)

public struct Point2D: Codable, Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct ContourGeometryMM: Codable, Equatable, Sendable {
    public let unit: String
    public let coordinateOrigin: String
    public let closedLoop: Bool
    public let outerContour: [Point2D]
    public let holes: [[Point2D]]

    public init(
        unit: String = "mm",
        coordinateOrigin: String = "bottom_left_mm",
        closedLoop: Bool = true,
        outerContour: [Point2D],
        holes: [[Point2D]] = []
    ) {
        self.unit = unit
        self.coordinateOrigin = coordinateOrigin
        self.closedLoop = closedLoop
        self.outerContour = outerContour
        self.holes = holes
    }

    enum CodingKeys: String, CodingKey {
        case unit
        case coordinateOrigin = "coordinate_origin"
        case closedLoop = "closed_loop"
        case outerContour = "outer_contour"
        case holes
    }
}

// MARK: - Measurement Dimensions & Ground Truth (QTY-09)

public struct MeasurementDimensions: Codable, Equatable, Sendable {
    public var boundingWidthMM: Double?
    public var boundingHeightMM: Double?
    public var thicknessMM: Double?
    public var lengthM: Double?
    public var outerDiameterMM: Double?
    public var innerDiameterMM: Double?
    public var wallThicknessMM: Double?
    public var coreDiameterMM: Double?
    public var coilWidthMM: Double?
    public var fillFactor: Double?
    public var unitWeightKgPerM: Double?
    public var sectionDesignation: String?
    public var bulkDensityMinKgPerM3: Double?
    public var bulkDensityMaxKgPerM3: Double?
    public var referencePlaneNote: String?
    public var occludedRegionNote: String?

    public init(
        boundingWidthMM: Double? = nil,
        boundingHeightMM: Double? = nil,
        thicknessMM: Double? = nil,
        lengthM: Double? = nil,
        outerDiameterMM: Double? = nil,
        innerDiameterMM: Double? = nil,
        wallThicknessMM: Double? = nil,
        coreDiameterMM: Double? = nil,
        coilWidthMM: Double? = nil,
        fillFactor: Double? = nil,
        unitWeightKgPerM: Double? = nil,
        sectionDesignation: String? = nil,
        bulkDensityMinKgPerM3: Double? = nil,
        bulkDensityMaxKgPerM3: Double? = nil,
        referencePlaneNote: String? = nil,
        occludedRegionNote: String? = nil
    ) {
        self.boundingWidthMM = boundingWidthMM
        self.boundingHeightMM = boundingHeightMM
        self.thicknessMM = thicknessMM
        self.lengthM = lengthM
        self.outerDiameterMM = outerDiameterMM
        self.innerDiameterMM = innerDiameterMM
        self.wallThicknessMM = wallThicknessMM
        self.coreDiameterMM = coreDiameterMM
        self.coilWidthMM = coilWidthMM
        self.fillFactor = fillFactor
        self.unitWeightKgPerM = unitWeightKgPerM
        self.sectionDesignation = sectionDesignation
        self.bulkDensityMinKgPerM3 = bulkDensityMinKgPerM3
        self.bulkDensityMaxKgPerM3 = bulkDensityMaxKgPerM3
        self.referencePlaneNote = referencePlaneNote
        self.occludedRegionNote = occludedRegionNote
    }

    enum CodingKeys: String, CodingKey {
        case boundingWidthMM = "bounding_width_mm"
        case boundingHeightMM = "bounding_height_mm"
        case thicknessMM = "thickness_mm"
        case lengthM = "length_m"
        case outerDiameterMM = "outer_diameter_mm"
        case innerDiameterMM = "inner_diameter_mm"
        case wallThicknessMM = "wall_thickness_mm"
        case coreDiameterMM = "core_diameter_mm"
        case coilWidthMM = "coil_width_mm"
        case fillFactor = "fill_factor"
        case unitWeightKgPerM = "unit_weight_kg_m"
        case sectionDesignation = "section_designation"
        case bulkDensityMinKgPerM3 = "bulk_density_min_kg_m3"
        case bulkDensityMaxKgPerM3 = "bulk_density_max_kg_m3"
        case referencePlaneNote = "reference_plane_note"
        case occludedRegionNote = "occluded_region_note"
    }
}

public struct MeasurementGroundTruth: Codable, Equatable, Sendable {
    public var confirmationStatus: GroundTruthStatus
    public var actualAreaM2: Double?
    public var actualLengthM: Double?
    public var actualWeightKg: Double?
    public var actualCount: Int?
    public var method: String?
    public var instrument: String?
    public var instrumentAccuracy: String?
    public var note: String?
    public var updatedAt: Date?

    public init(
        confirmationStatus: GroundTruthStatus = .unconfirmed,
        actualAreaM2: Double? = nil,
        actualLengthM: Double? = nil,
        actualWeightKg: Double? = nil,
        actualCount: Int? = nil,
        method: String? = nil,
        instrument: String? = nil,
        instrumentAccuracy: String? = nil,
        note: String? = nil,
        updatedAt: Date? = nil
    ) {
        self.confirmationStatus = confirmationStatus
        self.actualAreaM2 = actualAreaM2
        self.actualLengthM = actualLengthM
        self.actualWeightKg = actualWeightKg
        self.actualCount = actualCount
        self.method = method
        self.instrument = instrument
        self.instrumentAccuracy = instrumentAccuracy
        self.note = note
        self.updatedAt = updatedAt
    }

    public static let unconfirmed = MeasurementGroundTruth()

    enum CodingKeys: String, CodingKey {
        case confirmationStatus = "confirmation_status"
        case actualAreaM2 = "actual_area_m2"
        case actualLengthM = "actual_length_m"
        case actualWeightKg = "actual_weight_kg"
        case actualCount = "actual_count"
        case method
        case instrument
        case instrumentAccuracy = "instrument_accuracy"
        case note
        case updatedAt = "updated_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(confirmationStatus, forKey: .confirmationStatus)
        try c.encode(actualAreaM2, forKey: .actualAreaM2)
        try c.encode(actualLengthM, forKey: .actualLengthM)
        try c.encode(actualWeightKg, forKey: .actualWeightKg)
        try c.encode(actualCount, forKey: .actualCount)
        try c.encode(method, forKey: .method)
        try c.encode(instrument, forKey: .instrument)
        try c.encode(instrumentAccuracy, forKey: .instrumentAccuracy)
        try c.encode(note, forKey: .note)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

// MARK: - Remaining Quantity Measurement Record (Req 10, COM-08, AT-08)

public struct RemainingQuantityRecord: Codable, Equatable, Sendable, Identifiable {
    public let measurementId: String
    public let scanId: String
    public let schemaVersion: String
    public let timestamp: Date
    public let mode: ScannerMode
    public let algorithmVersion: String

    public var shapeType: MaterialShapeType
    public var status: MeasurementStatus
    public var calibrationMethod: CalibrationMethod
    public var markerSizeMM: Double?
    public var scaleMMPerPixel: Double?
    public var homographyMatrix: [Double]?
    public var contourGeometry: ContourGeometryMM?

    public var dimensions: MeasurementDimensions
    public var count: Int?
    public var areaM2: Double?
    public var outerAreaM2: Double?
    public var holesAreaM2: Double?
    public var volumeM3: Double?
    public var totalLengthM: Double?
    public var unrolledLengthM: Double?
    public var estimatedWeightKg: Double?
    public var weightRangeMinKg: Double?
    public var weightRangeMaxKg: Double?
    public var originalAreaM2: Double?
    public var remainingRatioPercent: Double?

    public var materialId: String?
    public var materialClass: MaterialClass?
    public var materialGrade: String?
    public var materialConfirmationStatus: ConfirmationState
    public var densityKgPerM3: Double?
    public var sourceIdentifyScanId: String?

    public var processingDurationMs: Double?
    public var uncertaintyNote: String?
    public var warnings: [String]
    public var qualityReport: CaptureQualityReport?
    public var inputEvidences: [InputEvidence]
    public var manualCorrections: [ManualCorrectionEntry]
    public var groundTruth: MeasurementGroundTruth
    public var imageBase64: String?
    public var imageWidth: Int?
    public var imageHeight: Int?
    public var provenance: ProvenanceRecord?
    public var retakeCount: Int
    public let disclaimer: String

    public var id: String { measurementId }

    public init(
        measurementId: String = UUID().uuidString.lowercased(),
        scanId: String = UUID().uuidString.lowercased(),
        schemaVersion: String = MetalScannerConstants.schemaVersionV2,
        timestamp: Date = Date(),
        mode: ScannerMode = .measure,
        algorithmVersion: String = MetalScannerConstants.measurementAlgorithmVersion,
        shapeType: MaterialShapeType,
        status: MeasurementStatus,
        calibrationMethod: CalibrationMethod = .uncalibrated,
        markerSizeMM: Double? = nil,
        scaleMMPerPixel: Double? = nil,
        homographyMatrix: [Double]? = nil,
        contourGeometry: ContourGeometryMM? = nil,
        dimensions: MeasurementDimensions = MeasurementDimensions(),
        count: Int? = nil,
        areaM2: Double? = nil,
        outerAreaM2: Double? = nil,
        holesAreaM2: Double? = nil,
        volumeM3: Double? = nil,
        totalLengthM: Double? = nil,
        unrolledLengthM: Double? = nil,
        estimatedWeightKg: Double? = nil,
        weightRangeMinKg: Double? = nil,
        weightRangeMaxKg: Double? = nil,
        originalAreaM2: Double? = nil,
        remainingRatioPercent: Double? = nil,
        materialId: String? = nil,
        materialClass: MaterialClass? = nil,
        materialGrade: String? = nil,
        materialConfirmationStatus: ConfirmationState = .unknown,
        densityKgPerM3: Double? = nil,
        sourceIdentifyScanId: String? = nil,
        processingDurationMs: Double? = nil,
        uncertaintyNote: String? = nil,
        warnings: [String] = [],
        qualityReport: CaptureQualityReport? = nil,
        inputEvidences: [InputEvidence] = [],
        manualCorrections: [ManualCorrectionEntry] = [],
        groundTruth: MeasurementGroundTruth = .unconfirmed,
        imageBase64: String? = nil,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        provenance: ProvenanceRecord? = nil,
        retakeCount: Int = 0,
        disclaimer: String = MetalScannerConstants.quantityDisclaimerText
    ) {
        self.measurementId = measurementId
        self.scanId = scanId
        self.schemaVersion = schemaVersion
        self.timestamp = timestamp
        self.mode = mode
        self.algorithmVersion = algorithmVersion
        self.shapeType = shapeType
        self.status = status
        self.calibrationMethod = calibrationMethod
        self.markerSizeMM = markerSizeMM
        self.scaleMMPerPixel = scaleMMPerPixel
        self.homographyMatrix = homographyMatrix
        self.contourGeometry = contourGeometry
        self.dimensions = dimensions
        self.count = count
        self.areaM2 = areaM2
        self.outerAreaM2 = outerAreaM2
        self.holesAreaM2 = holesAreaM2
        self.volumeM3 = volumeM3
        self.totalLengthM = totalLengthM
        self.unrolledLengthM = unrolledLengthM
        self.estimatedWeightKg = estimatedWeightKg
        self.weightRangeMinKg = weightRangeMinKg
        self.weightRangeMaxKg = weightRangeMaxKg
        self.originalAreaM2 = originalAreaM2
        self.remainingRatioPercent = remainingRatioPercent
        self.materialId = materialId
        self.materialClass = materialClass
        self.materialGrade = materialGrade
        self.materialConfirmationStatus = materialConfirmationStatus
        self.densityKgPerM3 = densityKgPerM3
        self.sourceIdentifyScanId = sourceIdentifyScanId
        self.processingDurationMs = processingDurationMs
        self.uncertaintyNote = uncertaintyNote
        self.warnings = warnings
        self.qualityReport = qualityReport
        self.inputEvidences = inputEvidences
        self.manualCorrections = manualCorrections
        self.groundTruth = groundTruth
        self.imageBase64 = imageBase64
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.provenance = provenance
        self.retakeCount = retakeCount
        self.disclaimer = disclaimer
    }

    enum CodingKeys: String, CodingKey {
        case measurementId = "measurement_id"
        case scanId = "scan_id"
        case schemaVersion = "schema_version"
        case timestamp
        case mode
        case algorithmVersion = "algorithm_version"
        case shapeType = "shape_type"
        case status
        case calibrationMethod = "calibration_method"
        case markerSizeMM = "marker_size_mm"
        case scaleMMPerPixel = "scale_mm_per_pixel"
        case homographyMatrix = "homography_matrix"
        case contourGeometry = "contour_geometry"
        case dimensions
        case count
        case areaM2 = "area_m2"
        case outerAreaM2 = "outer_area_m2"
        case holesAreaM2 = "holes_area_m2"
        case volumeM3 = "volume_m3"
        case totalLengthM = "total_length_m"
        case unrolledLengthM = "unrolled_length_m"
        case estimatedWeightKg = "estimated_weight_kg"
        case weightRangeMinKg = "weight_range_min_kg"
        case weightRangeMaxKg = "weight_range_max_kg"
        case originalAreaM2 = "original_area_m2"
        case remainingRatioPercent = "remaining_ratio_percent"
        case materialId = "material_id"
        case materialClass = "material_class"
        case materialGrade = "material_grade"
        case materialConfirmationStatus = "material_confirmation_status"
        case densityKgPerM3 = "density_kg_m3"
        case sourceIdentifyScanId = "source_identify_scan_id"
        case processingDurationMs = "processing_duration_ms"
        case uncertaintyNote = "uncertainty_note"
        case warnings
        case qualityReport = "quality_report"
        case inputEvidences = "input_evidences"
        case manualCorrections = "manual_corrections"
        case groundTruth = "ground_truth"
        case imageBase64 = "image_jpeg_base64"
        case imageWidth = "image_width"
        case imageHeight = "image_height"
        case provenance
        case retakeCount = "retake_count"
        case disclaimer
    }
}

public enum MeasurementExportError: Error, Equatable, Sendable {
    case encodingFailed
    case decodingFailed
    case missingMeasurementId
    case unsupportedSchemaVersion(String)
    case invalidBase64Image
}

public struct MeasurementRecordExporter: Sendable {
    public init() {}

    public func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public func encode(_ record: RemainingQuantityRecord) throws -> Data {
        do {
            return try makeEncoder().encode(record)
        } catch {
            throw MeasurementExportError.encodingFailed
        }
    }

    public func decode(from data: Data) throws -> RemainingQuantityRecord {
        let record: RemainingQuantityRecord
        do {
            record = try makeDecoder().decode(RemainingQuantityRecord.self, from: data)
        } catch {
            throw MeasurementExportError.decodingFailed
        }
        try validate(record)
        return record
    }

    public func validate(_ record: RemainingQuantityRecord) throws {
        guard !record.measurementId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MeasurementExportError.missingMeasurementId
        }
        guard record.schemaVersion.hasPrefix("2.") else {
            throw MeasurementExportError.unsupportedSchemaVersion(record.schemaVersion)
        }
        if let img = record.imageBase64, !img.isEmpty, Data(base64Encoded: img) == nil {
            throw MeasurementExportError.invalidBase64Image
        }
    }

    public func defaultFilename(for record: RemainingQuantityRecord) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = formatter.string(from: record.timestamp)
        let shortId = String(record.measurementId.prefix(8))
        return "measure_\(record.shapeType.rawValue)_\(stamp)_\(shortId).json"
    }
}

// MARK: - ScalarDB-Ready Idempotent Inventory Ledger (Req 9, AT-19)

public enum InventoryUpdateError: Error, Equatable, Sendable {
    case confirmationRequired
    case versionConflict(expected: Int, actual: Int)
    case missingMaterialId
}

public struct InventoryHistoryEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let idempotencyKey: String
    public let materialId: String
    public let version: Int
    public let measurementId: String
    public let areaM2: Double?
    public let estimatedWeightKg: Double?
    public let storageLocation: String?
    public let recordedAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        idempotencyKey: String,
        materialId: String,
        version: Int,
        measurementId: String,
        areaM2: Double?,
        estimatedWeightKg: Double?,
        storageLocation: String?,
        recordedAt: Date = Date()
    ) {
        self.id = id
        self.idempotencyKey = idempotencyKey
        self.materialId = materialId
        self.version = version
        self.measurementId = measurementId
        self.areaM2 = areaM2
        self.estimatedWeightKg = estimatedWeightKg
        self.storageLocation = storageLocation
        self.recordedAt = recordedAt
    }
}

public struct InventoryItemSnapshot: Codable, Equatable, Sendable {
    public let materialId: String
    public let version: Int
    public let latestMeasurementId: String
    public let areaM2: Double?
    public let estimatedWeightKg: Double?
    public let storageLocation: String?
    public let updatedAt: Date
}

/// Pure, append-only inventory update engine enforcing explicit confirmation, idempotency keys,
/// optimistic concurrency control, and immutable history (Req 9, AT-19).
public struct IdempotentInventoryLedger: Sendable {
    public private(set) var snapshots: [String: InventoryItemSnapshot] = [:]
    public private(set) var history: [InventoryHistoryEntry] = []
    private var processedKeys: [String: InventoryHistoryEntry] = [:]

    public init() {}

    public mutating func commitMeasurement(
        materialId: String,
        measurement: RemainingQuantityRecord,
        storageLocation: String?,
        expectedVersion: Int,
        idempotencyKey: String,
        userConfirmed: Bool,
        at date: Date = Date()
    ) throws -> InventoryHistoryEntry {
        guard userConfirmed else {
            throw InventoryUpdateError.confirmationRequired
        }
        let trimmedId = materialId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else {
            throw InventoryUpdateError.missingMaterialId
        }
        // Idempotent replay: return original entry without duplicate write or version bump.
        if let existing = processedKeys[idempotencyKey] {
            return existing
        }

        let currentVersion = snapshots[trimmedId]?.version ?? 0
        guard currentVersion == expectedVersion else {
            throw InventoryUpdateError.versionConflict(expected: expectedVersion, actual: currentVersion)
        }

        let nextVersion = currentVersion + 1
        let entry = InventoryHistoryEntry(
            idempotencyKey: idempotencyKey,
            materialId: trimmedId,
            version: nextVersion,
            measurementId: measurement.measurementId,
            areaM2: measurement.areaM2,
            estimatedWeightKg: measurement.estimatedWeightKg,
            storageLocation: storageLocation,
            recordedAt: date
        )
        snapshots[trimmedId] = InventoryItemSnapshot(
            materialId: trimmedId,
            version: nextVersion,
            latestMeasurementId: measurement.measurementId,
            areaM2: measurement.areaM2,
            estimatedWeightKg: measurement.estimatedWeightKg,
            storageLocation: storageLocation,
            updatedAt: date
        )
        history.append(entry)
        processedKeys[idempotencyKey] = entry
        return entry
    }
}
