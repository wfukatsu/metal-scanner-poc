import Foundation

// MARK: - On-Device Core ML / NPU Estimation Models (FR-18)

public enum OnDeviceMLStatus: String, Codable, Equatable, Sendable {
    case notTrained = "not_trained"
    case predicted
    case failed
}

/// On-device Core ML (Apple Neural Engine / `.all`) classification result stored alongside
/// rule-based and external AI results on the same `scan_id`.
/// Note: `classScores` are raw softmax model outputs, NOT calibrated probabilities (Req 7).
public struct OnDeviceMLResult: Codable, Equatable, Sendable {
    public let status: OnDeviceMLStatus
    public let predictedClass: MaterialClass?
    public let rawTopClass: MaterialClass?
    public let classScores: [String: Double]
    public let inferenceDurationMs: Double?
    public let trainedSampleCount: Int
    public let trainedClassCount: Int
    public let computeBackend: String
    public let rationale: [String]
    public let errorMessage: String?

    public init(
        status: OnDeviceMLStatus,
        predictedClass: MaterialClass?,
        rawTopClass: MaterialClass? = nil,
        classScores: [String: Double] = [:],
        inferenceDurationMs: Double? = nil,
        trainedSampleCount: Int = 0,
        trainedClassCount: Int = 0,
        computeBackend: String = "Core ML + Vision FeaturePrint (Apple Neural Engine / .all)",
        rationale: [String] = [],
        errorMessage: String? = nil
    ) {
        self.status = status
        self.predictedClass = predictedClass
        self.rawTopClass = rawTopClass
        self.classScores = classScores
        self.inferenceDurationMs = inferenceDurationMs
        self.trainedSampleCount = trainedSampleCount
        self.trainedClassCount = trainedClassCount
        self.computeBackend = computeBackend
        self.rationale = rationale
        self.errorMessage = errorMessage
    }

    public static func notTrained(
        sampleCount: Int = 0,
        classCount: Int = 0,
        computeBackend: String = "Core ML + Vision FeaturePrint (Apple Neural Engine / .all)"
    ) -> OnDeviceMLResult {
        OnDeviceMLResult(
            status: .notTrained,
            predictedClass: nil,
            rawTopClass: nil,
            classScores: [:],
            inferenceDurationMs: nil,
            trainedSampleCount: sampleCount,
            trainedClassCount: classCount,
            computeBackend: computeBackend,
            rationale: ["学習モードで2クラス以上のデータを登録し、オンデバイス学習を実行するとNPU推論が有効になります。"],
            errorMessage: nil
        )
    }

    public static func failed(
        message: String,
        sampleCount: Int = 0,
        classCount: Int = 0,
        computeBackend: String = "Core ML + Vision FeaturePrint (Apple Neural Engine / .all)"
    ) -> OnDeviceMLResult {
        OnDeviceMLResult(
            status: .failed,
            predictedClass: nil,
            rawTopClass: nil,
            classScores: [:],
            inferenceDurationMs: nil,
            trainedSampleCount: sampleCount,
            trainedClassCount: classCount,
            computeBackend: computeBackend,
            rationale: [],
            errorMessage: message
        )
    }

    /// Evaluates raw softmax outputs with an abstention threshold so low-margin outputs
    /// gracefully produce `.unknown` rather than overconfident misclassifications.
    public static func fromScores(
        classScores: [String: Double],
        inferenceDurationMs: Double,
        trainedSampleCount: Int,
        trainedClassCount: Int,
        computeBackend: String,
        minTopScore: Double = 0.55,
        minMargin: Double = 0.12
    ) -> OnDeviceMLResult {
        let sorted = classScores
            .compactMap { key, score -> (MaterialClass, Double)? in
                guard let mat = MaterialClass(rawValue: key), mat != .unknown, score.isFinite else {
                    return nil
                }
                return (mat, score)
            }
            .sorted { $0.1 > $1.1 }

        guard let top = sorted.first else {
            return .failed(
                message: "Core ML モデルから有効なクラススコアを取得できませんでした。",
                sampleCount: trainedSampleCount,
                classCount: trainedClassCount,
                computeBackend: computeBackend
            )
        }

        let secondScore = sorted.count > 1 ? sorted[1].1 : 0.0
        let margin = top.1 - secondScore

        if top.1 < minTopScore || margin < minMargin {
            return OnDeviceMLResult(
                status: .predicted,
                predictedClass: .unknown,
                rawTopClass: top.0,
                classScores: classScores,
                inferenceDurationMs: inferenceDurationMs,
                trainedSampleCount: trainedSampleCount,
                trainedClassCount: trainedClassCount,
                computeBackend: computeBackend,
                rationale: [
                    String(
                        format: "最上位候補は %@（モデル出力スコア %.2f、2位との差 %.2f）ですが、確信度基準を満たさないため判定不能（unknown）としました。",
                        top.0.displayNameJa, top.1, margin
                    ),
                    "※ モデル出力スコアは未校正の参考値であり、統計的確率ではありません。"
                ]
            )
        }

        var notes = [
            String(
                format: "オンデバイス Core ML モデルが %@ を最上位候補として推定しました（出力スコア %.2f、2位との差 %.2f）。",
                top.0.displayNameJa, top.1, margin
            ),
            "学習済みデータ（\(trainedClassCount)クラス・\(trainedSampleCount)サンプル）に基づく一次推定です。モデル出力スコアは校正済み確率ではありません。"
        ]
        if trainedSampleCount < 20 {
            notes.append("学習サンプル数が少ないため、多様な表面状態・照明条件の追加学習を推奨します。")
        }

        return OnDeviceMLResult(
            status: .predicted,
            predictedClass: top.0,
            rawTopClass: top.0,
            classScores: classScores,
            inferenceDurationMs: inferenceDurationMs,
            trainedSampleCount: trainedSampleCount,
            trainedClassCount: trainedClassCount,
            computeBackend: computeBackend,
            rationale: notes
        )
    }

    enum CodingKeys: String, CodingKey {
        case status
        case predictedClass = "predicted_class"
        case rawTopClass = "raw_top_class"
        case classScores = "class_scores"
        case inferenceDurationMs = "inference_duration_ms"
        case trainedSampleCount = "trained_sample_count"
        case trainedClassCount = "trained_class_count"
        case computeBackend = "compute_backend"
        case rationale
        case errorMessage = "error_message"
    }
}

// MARK: - On-Device Training Dataset & Metadata

public struct TrainingSampleRecord: Codable, Equatable, Sendable, Identifiable {
    public let sampleId: String
    public let createdAt: Date
    public let label: MaterialClass
    public let specimenId: String?
    public let surfaceCondition: String?
    public let features: FeatureSet
    public let featureVector: [Float]
    public let ambientThumbnailBase64: String
    public let flashThumbnailBase64: String

    public var id: String { sampleId }

    public init(
        sampleId: String = UUID().uuidString.lowercased(),
        createdAt: Date = Date(),
        label: MaterialClass,
        specimenId: String? = nil,
        surfaceCondition: String? = nil,
        features: FeatureSet,
        featureVector: [Float],
        ambientThumbnailBase64: String,
        flashThumbnailBase64: String
    ) {
        self.sampleId = sampleId
        self.createdAt = createdAt
        self.label = label
        self.specimenId = specimenId
        self.surfaceCondition = surfaceCondition
        self.features = features
        self.featureVector = featureVector
        self.ambientThumbnailBase64 = ambientThumbnailBase64
        self.flashThumbnailBase64 = flashThumbnailBase64
    }

    enum CodingKeys: String, CodingKey {
        case sampleId = "sample_id"
        case createdAt = "created_at"
        case label
        case specimenId = "specimen_id"
        case surfaceCondition = "surface_condition"
        case features
        case featureVector = "feature_vector"
        case ambientThumbnailBase64 = "ambient_thumbnail_base64"
        case flashThumbnailBase64 = "flash_thumbnail_base64"
    }
}

public struct TrainingModelMetadata: Codable, Equatable, Sendable {
    public var isTrained: Bool
    public var lastTrainedAt: Date?
    public var sampleCount: Int
    public var classCounts: [String: Int]
    public var epochs: Int
    public var finalLoss: Double?
    public var trainingDurationMs: Double?
    public var computeUnitsDescription: String
    public var featureExtractorBackend: String

    public var trainedClassCount: Int {
        classCounts.values.filter { $0 > 0 }.count
    }

    public init(
        isTrained: Bool = false,
        lastTrainedAt: Date? = nil,
        sampleCount: Int = 0,
        classCounts: [String: Int] = [:],
        epochs: Int = 0,
        finalLoss: Double? = nil,
        trainingDurationMs: Double? = nil,
        computeUnitsDescription: String = "Core ML computeUnits = .all (Apple Neural Engine / GPU / CPU)",
        featureExtractorBackend: String = "Vision FeaturePrint Rev2 (Apple Neural Engine)"
    ) {
        self.isTrained = isTrained
        self.lastTrainedAt = lastTrainedAt
        self.sampleCount = sampleCount
        self.classCounts = classCounts
        self.epochs = epochs
        self.finalLoss = finalLoss
        self.trainingDurationMs = trainingDurationMs
        self.computeUnitsDescription = computeUnitsDescription
        self.featureExtractorBackend = featureExtractorBackend
    }

    enum CodingKeys: String, CodingKey {
        case isTrained = "is_trained"
        case lastTrainedAt = "last_trained_at"
        case sampleCount = "sample_count"
        case classCounts = "class_counts"
        case epochs
        case finalLoss = "final_loss"
        case trainingDurationMs = "training_duration_ms"
        case computeUnitsDescription = "compute_units_description"
        case featureExtractorBackend = "feature_extractor_backend"
    }
}

// MARK: - Multimodal Feature Vector Builder (1552-dim)

public enum MultimodalFeatureVectorError: LocalizedError, Equatable, Sendable {
    case invalidEmbeddingDimension(expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidEmbeddingDimension(let expected, let actual):
            return "Vision FeaturePrint の次元数が一致しません（期待: \(expected), 実際: \(actual)）。"
        }
    }
}

/// Deterministically concatenates ambient Vision FeaturePrint (768),
/// flash Vision FeaturePrint (768), and optical/magnetic sensor features (16)
/// into a 1,552-dim Float32 vector matching `MetalMaterialClassifier.mlmodel`.
public struct MultimodalFeatureVectorBuilder: Sendable {
    public static let visionEmbeddingDim = 768
    public static let sensorFeatureDim = 16
    public static let totalDimension = visionEmbeddingDim * 2 + sensorFeatureDim // 1552
    /// Extended v2 feature vector dimension incorporating calibrated Lab, linear flash delta, and multi-angle BRDF features.
    public static let extendedSensorFeatureDim = 32
    public static let totalDimensionV2 = visionEmbeddingDim * 2 + extendedSensorFeatureDim // 1568

    public init() {}

    public func build(
        ambientVisionEmbedding: [Float],
        flashVisionEmbedding: [Float],
        features: FeatureSet
    ) throws -> [Float] {
        guard ambientVisionEmbedding.count == Self.visionEmbeddingDim else {
            throw MultimodalFeatureVectorError.invalidEmbeddingDimension(
                expected: Self.visionEmbeddingDim,
                actual: ambientVisionEmbedding.count
            )
        }
        guard flashVisionEmbedding.count == Self.visionEmbeddingDim else {
            throw MultimodalFeatureVectorError.invalidEmbeddingDimension(
                expected: Self.visionEmbeddingDim,
                actual: flashVisionEmbedding.count
            )
        }

        var vector: [Float] = []
        vector.reserveCapacity(Self.totalDimension)
        vector.append(contentsOf: l2Normalize(ambientVisionEmbedding))
        vector.append(contentsOf: l2Normalize(flashVisionEmbedding))
        vector.append(contentsOf: encodeSensorFeatures(features))
        return vector
    }

    /// Builds the 1,568-dim v2 multimodal feature vector (768 ambient + 768 flash + 32 radiometric/Lab/BRDF/magnetic).
    public func buildV2(
        ambientVisionEmbedding: [Float],
        flashVisionEmbedding: [Float],
        features: FeatureSet
    ) throws -> [Float] {
        guard ambientVisionEmbedding.count == Self.visionEmbeddingDim else {
            throw MultimodalFeatureVectorError.invalidEmbeddingDimension(
                expected: Self.visionEmbeddingDim,
                actual: ambientVisionEmbedding.count
            )
        }
        guard flashVisionEmbedding.count == Self.visionEmbeddingDim else {
            throw MultimodalFeatureVectorError.invalidEmbeddingDimension(
                expected: Self.visionEmbeddingDim,
                actual: flashVisionEmbedding.count
            )
        }

        var vector: [Float] = []
        vector.reserveCapacity(Self.totalDimensionV2)
        vector.append(contentsOf: l2Normalize(ambientVisionEmbedding))
        vector.append(contentsOf: l2Normalize(flashVisionEmbedding))
        vector.append(contentsOf: encodeExtendedSensorFeatures(features))
        return vector
    }

    /// Migrates a persisted v1 (1,552-dim) or v2 (1,568-dim) feature vector to the v2 1,568-dim layout
    /// by preserving the 1,536-dim Vision embeddings and re-encoding the 32-dim extended sensor block from `features`.
    public func migrateToV2(vector: [Float], features: FeatureSet) throws -> [Float] {
        if vector.count == Self.totalDimensionV2 {
            return vector
        }
        guard vector.count == Self.totalDimension else {
            throw MultimodalFeatureVectorError.invalidEmbeddingDimension(
                expected: Self.totalDimensionV2,
                actual: vector.count
            )
        }
        let visionPrefixCount = Self.visionEmbeddingDim * 2
        var migrated: [Float] = []
        migrated.reserveCapacity(Self.totalDimensionV2)
        migrated.append(contentsOf: vector.prefix(visionPrefixCount))
        migrated.append(contentsOf: encodeExtendedSensorFeatures(features))
        return migrated
    }

    /// Encodes 32-dim extended physical features: base 16 dims + 16 dims for RAW linear delta, Lab, calibration, and BRDF.
    public func encodeExtendedSensorFeatures(_ features: FeatureSet) -> [Float] {
        var base = encodeSensorFeatures(features)
        let raw = features.rawRadiometric
        let brdf = features.multiAngleBRDF

        let hasRaw: Float = raw != nil ? 1.0 : 0.0
        let hasCalib: Float = (raw?.usedColorCheckerCalibration == true) ? 1.0 : 0.0
        let ambLab = raw?.ambientLab
        let flLab = raw?.flashOnlyLab

        let ambL = Float(min(1.0, max(0.0, (ambLab?.medianL ?? 0.0) / 100.0)))
        let ambA = Float(min(1.0, max(-1.0, (ambLab?.medianA ?? 0.0) / 100.0)))
        let ambB = Float(min(1.0, max(-1.0, (ambLab?.medianB ?? 0.0) / 100.0)))
        let ambC = Float(min(1.0, max(0.0, (ambLab?.medianChroma ?? 0.0) / 100.0)))

        let flL = Float(min(1.0, max(0.0, (flLab?.medianL ?? 0.0) / 100.0)))
        let flA = Float(min(1.0, max(-1.0, (flLab?.medianA ?? 0.0) / 100.0)))
        let flB = Float(min(1.0, max(-1.0, (flLab?.medianB ?? 0.0) / 100.0)))
        let flC = Float(min(1.0, max(0.0, (flLab?.medianChroma ?? 0.0) / 100.0)))

        let eta = Float(min(1.0, max(0.0, (raw?.linearFlashDelta.flashContributionRatio ?? 0.0) / 2.0)))
        let rawClip = Float(min(1.0, max(0.0, raw?.flashLinear.clippedRatio ?? 0.0)))

        let hasBRDF: Float = (brdf != nil && (brdf?.angleCount ?? 0) >= 2) ? 1.0 : 0.0
        let decaySlope = Float(min(1.0, max(-1.0, (brdf?.specularDecaySlope ?? 0.0) * 10.0)))
        let chromaShift = Float(min(1.0, max(0.0, (brdf?.chromaShiftAcrossAngles ?? 0.0) / 50.0)))
        let anisotropy = Float(min(1.0, max(0.0, brdf?.meanAnisotropyIndex ?? 0.0)))

        base.append(contentsOf: [
            hasRaw, hasCalib,
            ambL, ambA, ambB, ambC,
            flL, flA, flB, flC,
            eta, rawClip,
            hasBRDF, decaySlope, chromaShift, anisotropy
        ])
        return base
    }

    public func encodeSensorFeatures(_ features: FeatureSet) -> [Float] {
        let magAvailable: Float = features.magneticField.deltaMicroTesla != nil ? 1.0 : 0.0
        let magScaled: Float = Float(min(1.0, max(0.0, (features.magneticField.deltaMicroTesla ?? 0.0) / 100.0)))
        let lumDelta = Float(min(1.0, max(-1.0, features.flashDelta.luminanceDelta)))
        let satDelta = Float(min(1.0, max(-1.0, features.flashDelta.saturationDelta)))

        return [
            Float(features.ambient.rgb.meanR),
            Float(features.ambient.rgb.meanG),
            Float(features.ambient.rgb.meanB),
            Float(features.ambient.meanSaturation),
            Float(features.ambient.meanLuminance),
            Float(features.ambient.clippedWhiteRatio),
            Float(features.flash.rgb.meanR),
            Float(features.flash.rgb.meanG),
            Float(features.flash.rgb.meanB),
            Float(features.flash.meanSaturation),
            Float(features.flash.meanLuminance),
            Float(features.flash.clippedWhiteRatio),
            lumDelta,
            satDelta,
            magAvailable,
            magScaled
        ]
    }

    private func l2Normalize(_ values: [Float]) -> [Float] {
        var sumSq: Float = 0.0
        for v in values {
            if v.isFinite {
                sumSq += v * v
            }
        }
        let norm = sqrt(sumSq)
        guard norm > 1e-6 else {
            return values.map { $0.isFinite ? $0 : 0.0 }
        }
        return values.map { $0.isFinite ? ($0 / norm) : 0.0 }
    }
}
