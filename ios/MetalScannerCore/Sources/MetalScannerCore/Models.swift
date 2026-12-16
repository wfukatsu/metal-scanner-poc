import Foundation

public enum MetalScannerConstants {
    public static let schemaVersion = "1.0.0"
    public static let schemaVersionV2 = "2.0.0"
    public static let localAlgorithmMethod = "rule_based_appearance_v1"
    public static let localAlgorithmVersion = "1.0.0"
    public static let measurementAlgorithmVersion = "2.0.0"
    public static let disclaimerText = "本結果は外観・内蔵センサーに基づく一次推定であり、化学組成分析・材料証明・品質保証には使用できません。"
    public static let quantityDisclaimerText = "本結果は写真・基準寸法・入力条件に基づく一次推定であり、取引用計量・材料証明・品質保証・自動加工指示には使用できません。"
    public static let reuseDisclaimerText = "本結果は2D輪郭に基づく再利用候補の参考提示です。加工前に現物寸法・材質特性・熱影響部・腐食・欠陥を必ず確認してください。"
    public static let flashDeltaMeasurementNote = "sRGB/JPEG 中央ROIの画素統計差分（物理的な反射率ではありません）"
}

// MARK: - Material Classes (Req 2.1)

public enum MaterialClass: String, Codable, CaseIterable, Sendable, Identifiable {
    case carbonSteel = "carbon_steel"
    case stainless = "stainless"
    case aluminum = "aluminum"
    case copper = "copper"
    case brass = "brass"
    case titanium = "titanium"
    case nonMetal = "non_metal"
    case unknown = "unknown"

    public var id: String { rawValue }

    public var displayNameJa: String {
        switch self {
        case .carbonSteel: return "鉄・炭素鋼"
        case .stainless: return "ステンレス"
        case .aluminum: return "アルミニウム"
        case .copper: return "銅"
        case .brass: return "真鍮"
        case .titanium: return "チタン"
        case .nonMetal: return "非金属"
        case .unknown: return "判定不能"
        }
    }

    public var representativeExamples: String {
        switch self {
        case .carbonSteel: return "SS400, S45C"
        case .stainless: return "SUS304, SUS316, SUS430"
        case .aluminum: return "A1050, A5052, A6061"
        case .copper: return "C1100, C1020"
        case .brass: return "C2600, C2801"
        case .titanium: return "純チタン, Ti-6Al-4V"
        case .nonMetal: return "樹脂, 木材, ガラス, 金属調樹脂"
        case .unknown: return "未知材料, 識別困難, 撮影不良"
        }
    }

    /// The 7 concrete ground-truth classes (excluding `unknown`).
    public static let groundTruthSelectableCases: [MaterialClass] = [
        .carbonSteel, .stainless, .aluminum, .copper, .brass, .titanium, .nonMetal
    ]

    public var isMajorMetal: Bool {
        switch self {
        case .carbonSteel, .stainless, .aluminum, .copper, .brass, .titanium:
            return true
        case .nonMetal, .unknown:
            return false
        }
    }
}

// MARK: - ROI & Images

public struct ROIRectNormalized: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// Default centered 35% square ROI.
    public static let defaultCenter = ROIRectNormalized(x: 0.325, y: 0.325, width: 0.35, height: 0.35)

    /// Compact centered 18% square ROI for small specimens (coins, fasteners, narrow bars).
    public static let smallCenter = ROIRectNormalized(x: 0.41, y: 0.41, width: 0.18, height: 0.18)

    /// Maps a preview/JPEG ROI captured at digital `zoomFactor` back to the uncropped 1× Bayer RAW sensor FOV.
    public func scaledForUncroppedSensor(zoomFactor: Double) -> ROIRectNormalized {
        let z = max(1.0, zoomFactor)
        guard z > 1.0001 else { return self }
        let w = width / z
        let h = height / z
        let cx = 0.5 + (x + width * 0.5 - 0.5) / z
        let cy = 0.5 + (y + height * 0.5 - 0.5) / z
        return ROIRectNormalized(
            x: max(0.0, min(1.0 - w, cx - w * 0.5)),
            y: max(0.0, min(1.0 - h, cy - h * 0.5)),
            width: w,
            height: h
        )
    }
}

public struct ScanImages: Codable, Equatable, Sendable {
    public let ambientROIImageBase64: String
    public let flashROIImageBase64: String
    public let imageFormat: String
    public let width: Int
    public let height: Int
    public let roiNormalized: ROIRectNormalized

    public init(
        ambientROIImageBase64: String,
        flashROIImageBase64: String,
        imageFormat: String = "jpeg",
        width: Int,
        height: Int,
        roiNormalized: ROIRectNormalized = .defaultCenter
    ) {
        self.ambientROIImageBase64 = ambientROIImageBase64
        self.flashROIImageBase64 = flashROIImageBase64
        self.imageFormat = imageFormat
        self.width = width
        self.height = height
        self.roiNormalized = roiNormalized
    }

    enum CodingKeys: String, CodingKey {
        case ambientROIImageBase64 = "ambient_roi_jpeg_base64"
        case flashROIImageBase64 = "flash_roi_jpeg_base64"
        case imageFormat = "image_format"
        case width
        case height
        case roiNormalized = "roi_normalized"
    }
}

// MARK: - Capture Conditions (FR-03)

public enum ParameterLockState: String, Codable, Equatable, Sendable {
    case locked
    case unlocked
    case unsupported
    case failed
}

public struct CaptureConditions: Codable, Equatable, Sendable {
    public let exposureLock: ParameterLockState
    public let whiteBalanceLock: ParameterLockState
    public let focusLock: ParameterLockState
    public let flashSupported: Bool
    public let flashFired: Bool
    public let constraints: [String]
    public let illuminationMode: IlluminationMode?
    public let capturedBayerRAW: Bool?
    public let ambientExposure: RawExposureMetadata?
    public let flashExposure: RawExposureMetadata?

    public init(
        exposureLock: ParameterLockState,
        whiteBalanceLock: ParameterLockState,
        focusLock: ParameterLockState,
        flashSupported: Bool,
        flashFired: Bool,
        constraints: [String] = [],
        illuminationMode: IlluminationMode? = nil,
        capturedBayerRAW: Bool? = nil,
        ambientExposure: RawExposureMetadata? = nil,
        flashExposure: RawExposureMetadata? = nil
    ) {
        self.exposureLock = exposureLock
        self.whiteBalanceLock = whiteBalanceLock
        self.focusLock = focusLock
        self.flashSupported = flashSupported
        self.flashFired = flashFired
        self.constraints = constraints
        self.illuminationMode = illuminationMode
        self.capturedBayerRAW = capturedBayerRAW
        self.ambientExposure = ambientExposure
        self.flashExposure = flashExposure
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.exposureLock = try container.decode(ParameterLockState.self, forKey: .exposureLock)
        self.whiteBalanceLock = try container.decode(ParameterLockState.self, forKey: .whiteBalanceLock)
        self.focusLock = try container.decode(ParameterLockState.self, forKey: .focusLock)
        self.flashSupported = try container.decode(Bool.self, forKey: .flashSupported)
        self.flashFired = try container.decode(Bool.self, forKey: .flashFired)
        self.constraints = try container.decodeIfPresent([String].self, forKey: .constraints) ?? []
        self.illuminationMode = try container.decodeIfPresent(IlluminationMode.self, forKey: .illuminationMode)
        self.capturedBayerRAW = try container.decodeIfPresent(Bool.self, forKey: .capturedBayerRAW)
        self.ambientExposure = try container.decodeIfPresent(RawExposureMetadata.self, forKey: .ambientExposure)
        self.flashExposure = try container.decodeIfPresent(RawExposureMetadata.self, forKey: .flashExposure)
    }

    enum CodingKeys: String, CodingKey {
        case exposureLock = "exposure_lock"
        case whiteBalanceLock = "white_balance_lock"
        case focusLock = "focus_lock"
        case flashSupported = "flash_supported"
        case flashFired = "flash_fired"
        case constraints
        case illuminationMode = "illumination_mode"
        case capturedBayerRAW = "captured_bayer_raw"
        case ambientExposure = "ambient_exposure"
        case flashExposure = "flash_exposure"
    }
}

// MARK: - Extracted Features (FR-04, FR-05)

public struct ChannelRGBStats: Codable, Equatable, Sendable {
    public let meanR: Double
    public let meanG: Double
    public let meanB: Double

    public init(meanR: Double, meanG: Double, meanB: Double) {
        self.meanR = meanR
        self.meanG = meanG
        self.meanB = meanB
    }

    enum CodingKeys: String, CodingKey {
        case meanR = "mean_r"
        case meanG = "mean_g"
        case meanB = "mean_b"
    }
}

public struct ImageROIStats: Codable, Equatable, Sendable {
    public let rgb: ChannelRGBStats
    public let meanSaturation: Double
    public let meanLuminance: Double
    public let clippedWhiteRatio: Double
    public let pixelCount: Int

    public init(
        rgb: ChannelRGBStats,
        meanSaturation: Double,
        meanLuminance: Double,
        clippedWhiteRatio: Double,
        pixelCount: Int
    ) {
        self.rgb = rgb
        self.meanSaturation = meanSaturation
        self.meanLuminance = meanLuminance
        self.clippedWhiteRatio = clippedWhiteRatio
        self.pixelCount = pixelCount
    }

    enum CodingKeys: String, CodingKey {
        case rgb
        case meanSaturation = "mean_saturation"
        case meanLuminance = "mean_luminance"
        case clippedWhiteRatio = "clipped_white_ratio"
        case pixelCount = "pixel_count"
    }
}

/// Difference between flash-lit and ambient sRGB/JPEG ROI statistics.
/// Explicitly NOT labeled as physical reflectance (FR-04).
public struct FlashImageDelta: Codable, Equatable, Sendable {
    public let luminanceDelta: Double
    public let saturationDelta: Double
    public let rDelta: Double
    public let gDelta: Double
    public let bDelta: Double
    public let measurementNote: String

    public init(
        luminanceDelta: Double,
        saturationDelta: Double,
        rDelta: Double,
        gDelta: Double,
        bDelta: Double,
        measurementNote: String = MetalScannerConstants.flashDeltaMeasurementNote
    ) {
        self.luminanceDelta = luminanceDelta
        self.saturationDelta = saturationDelta
        self.rDelta = rDelta
        self.gDelta = gDelta
        self.bDelta = bDelta
        self.measurementNote = measurementNote
    }

    enum CodingKeys: String, CodingKey {
        case luminanceDelta = "luminance_delta"
        case saturationDelta = "saturation_delta"
        case rDelta = "r_delta"
        case gDelta = "g_delta"
        case bDelta = "b_delta"
        case measurementNote = "measurement_note"
    }
}

public enum MagneticFieldStatus: String, Codable, Equatable, Sendable {
    case measured
    case baselineOnly = "baseline_only"
    case notMeasured = "not_measured"
    case sensorUnavailable = "sensor_unavailable"
    case measurementFailed = "measurement_failed"
}

/// Magnetic field baseline and specimen proximity delta in microtesla (µT).
/// Unknown/unavailable readings MUST be `nil` (encoded as JSON `null`), never `0`.
public struct MagneticFieldReading: Codable, Equatable, Sendable {
    public let status: MagneticFieldStatus
    public let baselineMicroTesla: Double?
    public let specimenMicroTesla: Double?
    public let deltaMicroTesla: Double?
    public let note: String?

    public init(
        status: MagneticFieldStatus,
        baselineMicroTesla: Double? = nil,
        specimenMicroTesla: Double? = nil,
        deltaMicroTesla: Double? = nil,
        note: String? = nil
    ) {
        self.status = status
        self.baselineMicroTesla = baselineMicroTesla
        self.specimenMicroTesla = specimenMicroTesla
        self.deltaMicroTesla = deltaMicroTesla
        self.note = note
    }

    public static func unavailable(reason: String) -> MagneticFieldReading {
        MagneticFieldReading(
            status: .sensorUnavailable,
            baselineMicroTesla: nil,
            specimenMicroTesla: nil,
            deltaMicroTesla: nil,
            note: reason
        )
    }

    public static func notMeasured(note: String? = "未計測") -> MagneticFieldReading {
        MagneticFieldReading(
            status: .notMeasured,
            baselineMicroTesla: nil,
            specimenMicroTesla: nil,
            deltaMicroTesla: nil,
            note: note
        )
    }

    public static func measured(baseline: Double, specimen: Double, note: String? = nil) -> MagneticFieldReading {
        MagneticFieldReading(
            status: .measured,
            baselineMicroTesla: baseline,
            specimenMicroTesla: specimen,
            deltaMicroTesla: abs(specimen - baseline),
            note: note
        )
    }

    enum CodingKeys: String, CodingKey {
        case status
        case baselineMicroTesla = "baseline_micro_tesla"
        case specimenMicroTesla = "specimen_micro_tesla"
        case deltaMicroTesla = "delta_micro_tesla"
        case note
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(status, forKey: .status)
        try container.encode(baselineMicroTesla, forKey: .baselineMicroTesla)
        try container.encode(specimenMicroTesla, forKey: .specimenMicroTesla)
        try container.encode(deltaMicroTesla, forKey: .deltaMicroTesla)
        try container.encode(note, forKey: .note)
    }
}

public struct FeatureSet: Codable, Equatable, Sendable {
    public let ambient: ImageROIStats
    public let flash: ImageROIStats
    public let flashDelta: FlashImageDelta
    public let magneticField: MagneticFieldReading
    public let rawRadiometric: RawRadiometricFeatureSet?
    public let multiAngleBRDF: MultiAngleBRDFSummary?

    public init(
        ambient: ImageROIStats,
        flash: ImageROIStats,
        flashDelta: FlashImageDelta,
        magneticField: MagneticFieldReading,
        rawRadiometric: RawRadiometricFeatureSet? = nil,
        multiAngleBRDF: MultiAngleBRDFSummary? = nil
    ) {
        self.ambient = ambient
        self.flash = flash
        self.flashDelta = flashDelta
        self.magneticField = magneticField
        self.rawRadiometric = rawRadiometric
        self.multiAngleBRDF = multiAngleBRDF
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ambient = try container.decode(ImageROIStats.self, forKey: .ambient)
        self.flash = try container.decode(ImageROIStats.self, forKey: .flash)
        self.flashDelta = try container.decode(FlashImageDelta.self, forKey: .flashDelta)
        self.magneticField = try container.decode(MagneticFieldReading.self, forKey: .magneticField)
        self.rawRadiometric = try container.decodeIfPresent(RawRadiometricFeatureSet.self, forKey: .rawRadiometric)
        self.multiAngleBRDF = try container.decodeIfPresent(MultiAngleBRDFSummary.self, forKey: .multiAngleBRDF)
    }

    enum CodingKeys: String, CodingKey {
        case ambient
        case flash
        case flashDelta = "flash_delta"
        case magneticField = "magnetic_field"
        case rawRadiometric = "raw_radiometric"
        case multiAngleBRDF = "multi_angle_brdf"
    }
}

// MARK: - Local Estimation Result (FR-06)

public enum LocalEstimationStatus: String, Codable, Equatable, Sendable {
    case succeeded
    case failed
}

public struct LocalEstimationResult: Codable, Equatable, Sendable {
    public let status: LocalEstimationStatus
    public let predictedClass: MaterialClass
    public let candidateClasses: [MaterialClass]
    public let rationale: [String]
    public let method: String
    public let algorithmVersion: String
    public let inferenceDurationMs: Double
    public let disclaimer: String
    public let errorMessage: String?

    public init(
        status: LocalEstimationStatus,
        predictedClass: MaterialClass,
        candidateClasses: [MaterialClass],
        rationale: [String],
        method: String = MetalScannerConstants.localAlgorithmMethod,
        algorithmVersion: String = MetalScannerConstants.localAlgorithmVersion,
        inferenceDurationMs: Double,
        disclaimer: String = MetalScannerConstants.disclaimerText,
        errorMessage: String? = nil
    ) {
        self.status = status
        self.predictedClass = predictedClass
        self.candidateClasses = candidateClasses
        self.rationale = rationale
        self.method = method
        self.algorithmVersion = algorithmVersion
        self.inferenceDurationMs = inferenceDurationMs
        self.disclaimer = disclaimer
        self.errorMessage = errorMessage
    }

    enum CodingKeys: String, CodingKey {
        case status
        case predictedClass = "predicted_class"
        case candidateClasses = "candidate_classes"
        case rationale
        case method
        case algorithmVersion = "algorithm_version"
        case inferenceDurationMs = "inference_duration_ms"
        case disclaimer
        case errorMessage = "error_message"
    }
}

// MARK: - External AI Estimation Result (FR-07, FR-13)

public enum ExternalAIStatus: String, Codable, Equatable, Sendable {
    case notRequested = "not_requested"
    case succeeded
    case refused
    case failed
}

public enum ExternalAIErrorCode: String, Codable, Equatable, Sendable, Error {
    case notConfigured = "not_configured"
    case consentRequired = "consent_required"
    case invalidURL = "invalid_url"
    case insecureTransport = "insecure_transport"
    case unauthorized
    case rateLimited = "rate_limited"
    case payloadTooLarge = "payload_too_large"
    case timeout
    case networkError = "network_error"
    case serverError = "server_error"
    case invalidResponse = "invalid_response"
    case modelRefusal = "model_refusal"
}

public struct ExternalAIResult: Codable, Equatable, Sendable {
    public let status: ExternalAIStatus
    public let predictedClass: MaterialClass?
    public let rationale: String?
    public let observedCues: [String]
    public let model: String?
    public let responseDurationMs: Double?
    public let disclaimer: String
    public let errorCode: ExternalAIErrorCode?
    public let errorMessage: String?

    public init(
        status: ExternalAIStatus,
        predictedClass: MaterialClass? = nil,
        rationale: String? = nil,
        observedCues: [String] = [],
        model: String? = nil,
        responseDurationMs: Double? = nil,
        disclaimer: String = MetalScannerConstants.disclaimerText,
        errorCode: ExternalAIErrorCode? = nil,
        errorMessage: String? = nil
    ) {
        self.status = status
        self.predictedClass = predictedClass
        self.rationale = rationale
        self.observedCues = observedCues
        self.model = model
        self.responseDurationMs = responseDurationMs
        self.disclaimer = disclaimer
        self.errorCode = errorCode
        self.errorMessage = errorMessage
    }

    public static let notRequested = ExternalAIResult(
        status: .notRequested,
        predictedClass: nil,
        rationale: nil,
        observedCues: [],
        model: nil,
        responseDurationMs: nil,
        disclaimer: MetalScannerConstants.disclaimerText,
        errorCode: nil,
        errorMessage: nil
    )

    public static func failure(
        code: ExternalAIErrorCode,
        message: String,
        model: String? = nil,
        responseDurationMs: Double? = nil
    ) -> ExternalAIResult {
        ExternalAIResult(
            status: .failed,
            predictedClass: nil,
            rationale: nil,
            observedCues: [],
            model: model,
            responseDurationMs: responseDurationMs,
            disclaimer: MetalScannerConstants.disclaimerText,
            errorCode: code,
            errorMessage: message
        )
    }

    public static func refusal(
        reason: String,
        model: String?,
        responseDurationMs: Double?
    ) -> ExternalAIResult {
        ExternalAIResult(
            status: .refused,
            predictedClass: .unknown,
            rationale: reason,
            observedCues: [],
            model: model,
            responseDurationMs: responseDurationMs,
            disclaimer: MetalScannerConstants.disclaimerText,
            errorCode: .modelRefusal,
            errorMessage: reason
        )
    }

    enum CodingKeys: String, CodingKey {
        case status
        case predictedClass = "predicted_class"
        case rationale
        case observedCues = "observed_cues"
        case model
        case responseDurationMs = "response_duration_ms"
        case disclaimer
        case errorCode = "error_code"
        case errorMessage = "error_message"
    }
}

// MARK: - Comparison (FR-08)

public enum ComparisonStatus: String, Codable, Equatable, Sendable {
    case notComparable = "not_comparable"
    case matched
    case mismatched
    case aiRefused = "ai_refused"
    case aiFailed = "ai_failed"
}

public struct ComparisonSummary: Codable, Equatable, Sendable {
    public let status: ComparisonStatus
    public let localPredictedClass: MaterialClass
    public let aiPredictedClass: MaterialClass?
    public let summaryText: String

    public init(
        status: ComparisonStatus,
        localPredictedClass: MaterialClass,
        aiPredictedClass: MaterialClass?,
        summaryText: String
    ) {
        self.status = status
        self.localPredictedClass = localPredictedClass
        self.aiPredictedClass = aiPredictedClass
        self.summaryText = summaryText
    }

    public static func evaluate(local: LocalEstimationResult, ai: ExternalAIResult) -> ComparisonSummary {
        switch ai.status {
        case .notRequested:
            return ComparisonSummary(
                status: .notComparable,
                localPredictedClass: local.predictedClass,
                aiPredictedClass: nil,
                summaryText: "外部AI未実行（ローカル推定のみ）"
            )
        case .refused:
            return ComparisonSummary(
                status: .aiRefused,
                localPredictedClass: local.predictedClass,
                aiPredictedClass: ai.predictedClass,
                summaryText: "外部AIが判定を拒否しました"
            )
        case .failed:
            return ComparisonSummary(
                status: .aiFailed,
                localPredictedClass: local.predictedClass,
                aiPredictedClass: nil,
                summaryText: "外部AIの推定に失敗しました"
            )
        case .succeeded:
            guard let aiClass = ai.predictedClass else {
                return ComparisonSummary(
                    status: .aiFailed,
                    localPredictedClass: local.predictedClass,
                    aiPredictedClass: nil,
                    summaryText: "外部AIの推定クラスが欠落しています"
                )
            }
            if local.predictedClass == aiClass {
                return ComparisonSummary(
                    status: .matched,
                    localPredictedClass: local.predictedClass,
                    aiPredictedClass: aiClass,
                    summaryText: "一致（\(local.predictedClass.displayNameJa)）"
                )
            } else {
                return ComparisonSummary(
                    status: .mismatched,
                    localPredictedClass: local.predictedClass,
                    aiPredictedClass: aiClass,
                    summaryText: "不一致（ローカル: \(local.predictedClass.displayNameJa) / 外部AI: \(aiClass.displayNameJa)）"
                )
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case status
        case localPredictedClass = "local_predicted_class"
        case aiPredictedClass = "ai_predicted_class"
        case summaryText = "summary_text"
    }
}

// MARK: - Ground Truth (FR-09)

public enum GroundTruthStatus: String, Codable, Equatable, Sendable {
    case unconfirmed
    case confirmed
}

public struct GroundTruthRecord: Codable, Equatable, Sendable {
    public let status: GroundTruthStatus
    public let materialClass: MaterialClass?
    public let note: String?
    public let updatedAt: Date?

    public init(
        status: GroundTruthStatus,
        materialClass: MaterialClass?,
        note: String? = nil,
        updatedAt: Date? = nil
    ) {
        self.status = status
        if status == .confirmed, let materialClass, materialClass != .unknown {
            self.materialClass = materialClass
        } else {
            self.materialClass = nil
        }
        self.note = note
        self.updatedAt = updatedAt
    }

    public static let unconfirmed = GroundTruthRecord(
        status: .unconfirmed,
        materialClass: nil,
        note: nil,
        updatedAt: nil
    )

    public static func confirmed(_ material: MaterialClass, note: String? = nil, at date: Date = Date()) -> GroundTruthRecord {
        precondition(material != .unknown, "Confirmed ground truth must be one of the 7 concrete classes.")
        return GroundTruthRecord(
            status: .confirmed,
            materialClass: material,
            note: note,
            updatedAt: date
        )
    }

    enum CodingKeys: String, CodingKey {
        case status
        case materialClass = "material_class"
        case note
        case updatedAt = "updated_at"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(status, forKey: .status)
        try container.encode(materialClass, forKey: .materialClass)
        try container.encode(note, forKey: .note)
        try container.encode(updatedAt, forKey: .updatedAt)
    }
}

// MARK: - Provenance (Optional P1-ready metadata)

public struct ProvenanceRecord: Codable, Equatable, Sendable {
    public let specimenId: String?
    public let lotId: String?
    public let verificationMethod: String?
    public let surfaceCondition: String?
    public let deviceModel: String?
    public let osVersion: String?
    public let appVersion: String?
    public let lightingEnvId: String?
    public let calibrationId: String?
    public let alloyGrade: String?

    public init(
        specimenId: String? = nil,
        lotId: String? = nil,
        verificationMethod: String? = nil,
        surfaceCondition: String? = nil,
        deviceModel: String? = nil,
        osVersion: String? = nil,
        appVersion: String? = nil,
        lightingEnvId: String? = nil,
        calibrationId: String? = nil,
        alloyGrade: String? = nil
    ) {
        self.specimenId = specimenId
        self.lotId = lotId
        self.verificationMethod = verificationMethod
        self.surfaceCondition = surfaceCondition
        self.deviceModel = deviceModel
        self.osVersion = osVersion
        self.appVersion = appVersion
        self.lightingEnvId = lightingEnvId
        self.calibrationId = calibrationId
        self.alloyGrade = alloyGrade
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.specimenId = try container.decodeIfPresent(String.self, forKey: .specimenId)
        self.lotId = try container.decodeIfPresent(String.self, forKey: .lotId)
        self.verificationMethod = try container.decodeIfPresent(String.self, forKey: .verificationMethod)
        self.surfaceCondition = try container.decodeIfPresent(String.self, forKey: .surfaceCondition)
        self.deviceModel = try container.decodeIfPresent(String.self, forKey: .deviceModel)
        self.osVersion = try container.decodeIfPresent(String.self, forKey: .osVersion)
        self.appVersion = try container.decodeIfPresent(String.self, forKey: .appVersion)
        self.lightingEnvId = try container.decodeIfPresent(String.self, forKey: .lightingEnvId)
        self.calibrationId = try container.decodeIfPresent(String.self, forKey: .calibrationId)
        self.alloyGrade = try container.decodeIfPresent(String.self, forKey: .alloyGrade)
    }

    enum CodingKeys: String, CodingKey {
        case specimenId = "specimen_id"
        case lotId = "lot_id"
        case verificationMethod = "verification_method"
        case surfaceCondition = "surface_condition"
        case deviceModel = "device_model"
        case osVersion = "os_version"
        case appVersion = "app_version"
        case lightingEnvId = "lighting_env_id"
        case calibrationId = "calibration_id"
        case alloyGrade = "alloy_grade"
    }
}

// MARK: - Scan Record (Req 7, FR-10)

public struct ScanRecord: Codable, Equatable, Sendable, Identifiable {
    public let schemaVersion: String
    public let scanId: String
    public let timestamp: Date
    public let mode: ScannerMode
    public let images: ScanImages
    public let captureConditions: CaptureConditions
    public let features: FeatureSet
    public let localResult: LocalEstimationResult
    public var coreMLResult: OnDeviceMLResult?
    public var refinedResult: PrecisionRefinementResult?
    public var aiResult: ExternalAIResult
    public var comparison: ComparisonSummary
    public var groundTruth: GroundTruthRecord
    public var provenance: ProvenanceRecord?
    public var manualCorrections: [ManualCorrectionEntry]
    public let disclaimer: String

    public var id: String { scanId }

    public init(
        schemaVersion: String = MetalScannerConstants.schemaVersion,
        scanId: String = UUID().uuidString.lowercased(),
        timestamp: Date = Date(),
        mode: ScannerMode = .identify,
        images: ScanImages,
        captureConditions: CaptureConditions,
        features: FeatureSet,
        localResult: LocalEstimationResult,
        coreMLResult: OnDeviceMLResult? = nil,
        refinedResult: PrecisionRefinementResult? = nil,
        aiResult: ExternalAIResult = .notRequested,
        comparison: ComparisonSummary? = nil,
        groundTruth: GroundTruthRecord = .unconfirmed,
        provenance: ProvenanceRecord? = nil,
        manualCorrections: [ManualCorrectionEntry] = [],
        disclaimer: String = MetalScannerConstants.disclaimerText
    ) {
        self.schemaVersion = schemaVersion
        self.scanId = scanId
        self.timestamp = timestamp
        self.mode = mode
        self.images = images
        self.captureConditions = captureConditions
        self.features = features
        self.localResult = localResult
        self.coreMLResult = coreMLResult
        self.refinedResult = refinedResult
        self.aiResult = aiResult
        self.comparison = comparison ?? ComparisonSummary.evaluate(local: localResult, ai: aiResult)
        self.groundTruth = groundTruth
        self.provenance = provenance
        self.manualCorrections = manualCorrections
        self.disclaimer = disclaimer
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(String.self, forKey: .schemaVersion)
        self.scanId = try container.decode(String.self, forKey: .scanId)
        self.timestamp = try container.decode(Date.self, forKey: .timestamp)
        self.mode = try container.decodeIfPresent(ScannerMode.self, forKey: .mode) ?? .identify
        self.images = try container.decode(ScanImages.self, forKey: .images)
        self.captureConditions = try container.decode(CaptureConditions.self, forKey: .captureConditions)
        self.features = try container.decode(FeatureSet.self, forKey: .features)
        self.localResult = try container.decode(LocalEstimationResult.self, forKey: .localResult)
        self.coreMLResult = try container.decodeIfPresent(OnDeviceMLResult.self, forKey: .coreMLResult)
        self.refinedResult = try container.decodeIfPresent(PrecisionRefinementResult.self, forKey: .refinedResult)
        self.aiResult = try container.decode(ExternalAIResult.self, forKey: .aiResult)
        self.comparison = try container.decode(ComparisonSummary.self, forKey: .comparison)
        self.groundTruth = try container.decode(GroundTruthRecord.self, forKey: .groundTruth)
        self.provenance = try container.decodeIfPresent(ProvenanceRecord.self, forKey: .provenance)
        self.manualCorrections = try container.decodeIfPresent([ManualCorrectionEntry].self, forKey: .manualCorrections) ?? []
        self.disclaimer = try container.decode(String.self, forKey: .disclaimer)
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case scanId = "scan_id"
        case timestamp
        case mode
        case images
        case captureConditions = "capture_conditions"
        case features
        case localResult = "local_result"
        case coreMLResult = "coreml_result"
        case refinedResult = "refined_result"
        case aiResult = "ai_result"
        case comparison
        case groundTruth = "ground_truth"
        case provenance
        case manualCorrections = "manual_corrections"
        case disclaimer
    }
}
