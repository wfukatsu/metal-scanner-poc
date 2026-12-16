import CoreGraphics
@preconcurrency import CoreML
import Foundation
import MetalScannerCore
import UIKit

public enum OnDeviceCoreMLError: LocalizedError, Sendable {
    case baseModelMissing
    case insufficientClasses(current: Int)
    case insufficientSamples(current: Int)
    case invalidLabel
    case trainingFailed(String)
    case invalidScanImages

    public var errorDescription: String? {
        switch self {
        case .baseModelMissing:
            return "バンドル内の更新可能 Core ML モデル（MetalMaterialClassifier.mlmodelc）が見つかりません。"
        case .insufficientClasses(let current):
            return "オンデバイス学習には最低 2 種類以上の材質クラスが必要です（現在 \(current) クラス）。"
        case .insufficientSamples(let current):
            return "学習サンプル数が不足しています（現在 \(current) 件）。"
        case .invalidLabel:
            return "学習ラベルには判定不能（unknown）以外の 7 クラスのいずれかを選択してください。"
        case .trainingFailed(let detail):
            return "オンデバイス学習に失敗しました: \(detail)"
        case .invalidScanImages:
            return "スキャン画像から ROI を復元できませんでした。"
        }
    }
}

/// Manages the on-device labeled dataset, Apple Neural Engine (NPU) feature extraction,
/// Core ML `MLUpdateTask` on-device neural network training, and real-time Core ML inference (FR-18).
@MainActor
public final class OnDeviceCoreMLTrainer: ObservableObject {
    @Published public private(set) var samples: [TrainingSampleRecord] = []
    @Published public private(set) var metadata: TrainingModelMetadata = TrainingModelMetadata()
    @Published public private(set) var isTraining: Bool = false
    @Published public private(set) var currentEpoch: Int = 0
    @Published public private(set) var totalEpochs: Int = 25
    @Published public private(set) var currentLoss: Double? = nil
    @Published public private(set) var statusMessage: String = "学習データ未登録（2クラス以上登録して学習を実行してください）"
    @Published public private(set) var isNeuralEngineAvailable: Bool

    public var classCounts: [MaterialClass: Int] {
        var counts: [MaterialClass: Int] = [:]
        for material in MaterialClass.groundTruthSelectableCases {
            counts[material] = 0
        }
        for sample in samples {
            counts[sample.label, default: 0] += 1
        }
        return counts
    }

    public var distinctClassCount: Int {
        classCounts.values.filter { $0 > 0 }.count
    }

    public var canTrain: Bool {
        !isTraining && samples.count >= 2 && distinctClassCount >= 2
    }

    public var hasUnsyncedChanges: Bool {
        guard metadata.isTrained else { return !samples.isEmpty }
        return metadata.sampleCount != samples.count || metadata.trainedClassCount != distinctClassCount
    }

    private let featurePrintService = NPUFeaturePrintService()
    private let storageDirectory: URL
    private let samplesFileURL: URL
    private let metadataFileURL: URL
    private let updatedModelURL: URL
    private var loadedModel: MLModel?

    public init() {
        self.isNeuralEngineAvailable = NPUFeaturePrintService.isNeuralEnginePresent

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("MetalScannerOnDeviceML", isDirectory: true)
        self.storageDirectory = dir
        self.samplesFileURL = dir.appendingPathComponent("training_samples.json")
        self.metadataFileURL = dir.appendingPathComponent("training_metadata.json")
        self.updatedModelURL = dir.appendingPathComponent("MetalMaterialClassifier_updated.mlmodelc", isDirectory: true)

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        loadPersistedState()
    }

    /// Registers a newly captured specimen pair into the on-device training dataset by extracting
    /// 1,552-dim NPU Vision FeaturePrint + optical/magnetic features.
    public func addSample(
        label: MaterialClass,
        ambientROI: CGImage,
        flashROI: CGImage,
        ambientJPEG: Data,
        flashJPEG: Data,
        features: FeatureSet,
        specimenId: String?,
        surfaceCondition: String?
    ) async throws -> TrainingSampleRecord {
        guard label != .unknown else {
            throw OnDeviceCoreMLError.invalidLabel
        }

        let service = self.featurePrintService
        let vector = try await Task.detached(priority: .userInitiated) {
            try service.extractMultimodalVector(
                ambientROI: ambientROI,
                flashROI: flashROI,
                features: features
            )
        }.value

        let thumbAmbient = makeCompactThumbnailBase64(from: ambientJPEG)
        let thumbFlash = makeCompactThumbnailBase64(from: flashJPEG)

        let record = TrainingSampleRecord(
            label: label,
            specimenId: specimenId,
            surfaceCondition: surfaceCondition,
            features: features,
            featureVector: vector,
            ambientThumbnailBase64: thumbAmbient,
            flashThumbnailBase64: thumbFlash
        )

        samples.insert(record, at: 0)
        persistSamples()
        updateIdleStatusMessage()
        return record
    }

    /// Adds an already-captured `ScanRecord` (after ground truth confirmation) into the training dataset.
    public func addSample(from scan: ScanRecord, label: MaterialClass) async throws -> TrainingSampleRecord {
        guard label != .unknown else {
            throw OnDeviceCoreMLError.invalidLabel
        }
        guard let ambientData = Data(base64Encoded: scan.images.ambientROIImageBase64),
              let flashData = Data(base64Encoded: scan.images.flashROIImageBase64),
              let ambientUI = UIImage(data: ambientData),
              let flashUI = UIImage(data: flashData),
              let ambientCG = ambientUI.cgImage,
              let flashCG = flashUI.cgImage else {
            throw OnDeviceCoreMLError.invalidScanImages
        }

        return try await addSample(
            label: label,
            ambientROI: ambientCG,
            flashROI: flashCG,
            ambientJPEG: ambientData,
            flashJPEG: flashData,
            features: scan.features,
            specimenId: scan.provenance?.specimenId,
            surfaceCondition: scan.provenance?.surfaceCondition
        )
    }

    public func deleteSample(id: String) {
        samples.removeAll { $0.sampleId == id }
        persistSamples()
        updateIdleStatusMessage()
    }

    public func clearAllSamples() {
        samples = []
        persistSamples()
        resetTrainedModel()
    }

    public func resetTrainedModel() {
        loadedModel = nil
        try? FileManager.default.removeItem(at: updatedModelURL)
        metadata = TrainingModelMetadata(
            isTrained: false,
            lastTrainedAt: nil,
            sampleCount: 0,
            classCounts: [:],
            epochs: 0,
            finalLoss: nil,
            trainingDurationMs: nil,
            computeUnitsDescription: NPUFeaturePrintService.backendSummary,
            featureExtractorBackend: isNeuralEngineAvailable
                ? "Vision FeaturePrint Rev2 (Apple Neural Engine)"
                : "Vision FeaturePrint Rev2 (Core ML)"
        )
        persistMetadata()
        updateIdleStatusMessage()
    }

    /// Runs on-device Core ML neural network training via `MLUpdateTask` using `computeUnits = .all`
    /// starting from the bundled updatable base model and persists the updated `.mlmodelc`.
    public func trainModel(epochs: Int = 25, learningRate: Double = 0.005) async throws {
        guard !isTraining else { return }
        guard samples.count >= 2 else {
            throw OnDeviceCoreMLError.insufficientSamples(current: samples.count)
        }
        guard distinctClassCount >= 2 else {
            throw OnDeviceCoreMLError.insufficientClasses(current: distinctClassCount)
        }
        guard let baseModelURL = Bundle.main.url(
            forResource: "MetalMaterialClassifier",
            withExtension: "mlmodelc"
        ) else {
            throw OnDeviceCoreMLError.baseModelMissing
        }

        let clampedEpochs = max(5, min(150, epochs))
        let clampedLR = max(0.0005, min(0.05, learningRate))
        let snapshotSamples = self.samples
        let destinationURL = self.updatedModelURL

        isTraining = true
        currentEpoch = 0
        totalEpochs = clampedEpochs
        currentLoss = nil
        statusMessage = "Core ML / NPU でオンデバイス学習を実行中..."
        defer { isTraining = false }

        let start = CFAbsoluteTimeGetCurrent()

        let outcome = try await CoreMLUpdateRunner.runUpdate(
            baseModelURL: baseModelURL,
            destinationURL: destinationURL,
            samples: snapshotSamples,
            epochs: clampedEpochs,
            learningRate: clampedLR,
            onEpochEnd: { [weak self] epoch, loss in
                Task { @MainActor [weak self] in
                    self?.currentEpoch = epoch
                    self?.currentLoss = loss
                    if let loss {
                        self?.statusMessage = String(
                            format: "学習中: Epoch %d / %d（Loss: %.4f）",
                            epoch, clampedEpochs, loss
                        )
                    } else {
                        self?.statusMessage = "学習中: Epoch \(epoch) / \(clampedEpochs)"
                    }
                }
            }
        )

        let durationMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        // Load newly updated compiled Core ML model targeting Apple Neural Engine / .all
        let config = MLModelConfiguration()
        config.computeUnits = .all
        self.loadedModel = try MLModel(contentsOf: destinationURL, configuration: config)

        var rawCounts: [String: Int] = [:]
        for sample in snapshotSamples {
            rawCounts[sample.label.rawValue, default: 0] += 1
        }

        self.metadata = TrainingModelMetadata(
            isTrained: true,
            lastTrainedAt: Date(),
            sampleCount: snapshotSamples.count,
            classCounts: rawCounts,
            epochs: clampedEpochs,
            finalLoss: outcome.finalLoss,
            trainingDurationMs: (durationMs * 100.0).rounded() / 100.0,
            computeUnitsDescription: NPUFeaturePrintService.backendSummary,
            featureExtractorBackend: isNeuralEngineAvailable
                ? "Vision FeaturePrint Rev2 (Apple Neural Engine)"
                : "Vision FeaturePrint Rev2 (Core ML)"
        )
        persistMetadata()

        if let loss = outcome.finalLoss {
            statusMessage = String(
                format: "学習完了（%dクラス・%d件 / %.0f ms / Loss %.4f）",
                distinctClassCount, snapshotSamples.count, durationMs, loss
            )
        } else {
            statusMessage = String(
                format: "学習完了（%dクラス・%d件 / %.0f ms）",
                distinctClassCount, snapshotSamples.count, durationMs
            )
        }
    }

    /// Runs on-device NPU FeaturePrint extraction + Core ML neural network inference (`computeUnits = .all`).
    public func predict(
        ambientROI: CGImage,
        flashROI: CGImage,
        features: FeatureSet
    ) async -> OnDeviceMLResult {
        let backend = NPUFeaturePrintService.backendSummary
        guard metadata.isTrained else {
            return .notTrained(
                sampleCount: samples.count,
                classCount: distinctClassCount,
                computeBackend: backend
            )
        }

        if loadedModel == nil, FileManager.default.fileExists(atPath: updatedModelURL.path) {
            let config = MLModelConfiguration()
            config.computeUnits = .all
            loadedModel = try? MLModel(contentsOf: updatedModelURL, configuration: config)
        }

        guard let model = loadedModel else {
            return .notTrained(
                sampleCount: samples.count,
                classCount: distinctClassCount,
                computeBackend: backend
            )
        }

        let service = self.featurePrintService
        let trainedSamples = metadata.sampleCount
        let trainedClasses = metadata.trainedClassCount

        return await Task.detached(priority: .userInitiated) {
            let start = CFAbsoluteTimeGetCurrent()
            do {
                let vector = try service.extractMultimodalVector(
                    ambientROI: ambientROI,
                    flashROI: flashROI,
                    features: features
                )
                let multiArray = try CoreMLUpdateRunner.makeFeatureMultiArray(from: vector)
                let inputProvider = try MLDictionaryFeatureProvider(dictionary: [
                    "features": MLFeatureValue(multiArray: multiArray)
                ])
                let output = try model.prediction(from: inputProvider)
                let durationMs = ((CFAbsoluteTimeGetCurrent() - start) * 1000.0 * 100.0).rounded() / 100.0

                guard let probDict = output.featureValue(for: "classProbability")?.dictionaryValue else {
                    return OnDeviceMLResult.failed(
                        message: "Core ML モデルから classProbability 出力を取得できませんでした。",
                        sampleCount: trainedSamples,
                        classCount: trainedClasses,
                        computeBackend: backend
                    )
                }

                var scores: [String: Double] = [:]
                for (key, value) in probDict {
                    if let keyStr = key as? String {
                        scores[keyStr] = value.doubleValue
                    }
                }

                return OnDeviceMLResult.fromScores(
                    classScores: scores,
                    inferenceDurationMs: durationMs,
                    trainedSampleCount: trainedSamples,
                    trainedClassCount: trainedClasses,
                    computeBackend: backend
                )
            } catch {
                return OnDeviceMLResult.failed(
                    message: error.localizedDescription,
                    sampleCount: trainedSamples,
                    classCount: trainedClasses,
                    computeBackend: backend
                )
            }
        }.value
    }

    /// Fast single-frame ambient NPU inference for real-time live preview ("hold camera up" mode).
    /// Returns raw class scores and inference latency in ms, or `nil` when the model is not yet trained.
    public func predictLiveAmbientScores(
        ambientROI: CGImage,
        ambientFeatures: FeatureSet
    ) async -> (scores: [String: Double], durationMs: Double)? {
        guard metadata.isTrained else { return nil }

        if loadedModel == nil, FileManager.default.fileExists(atPath: updatedModelURL.path) {
            let config = MLModelConfiguration()
            config.computeUnits = .all
            loadedModel = try? MLModel(contentsOf: updatedModelURL, configuration: config)
        }
        guard let model = loadedModel else { return nil }

        let service = self.featurePrintService
        let builder = MultimodalFeatureVectorBuilder()

        return await Task.detached(priority: .utility) {
            let start = CFAbsoluteTimeGetCurrent()
            do {
                // Single Vision FeaturePrint pass on Apple Neural Engine for fast real-time HUD (~15-30ms)
                let ambientEmb = try service.extractEmbedding(from: ambientROI)
                let vector = try builder.buildV2(
                    ambientVisionEmbedding: ambientEmb,
                    flashVisionEmbedding: ambientEmb,
                    features: ambientFeatures
                )
                let multiArray = try CoreMLUpdateRunner.makeFeatureMultiArray(from: vector)
                let inputProvider = try MLDictionaryFeatureProvider(dictionary: [
                    "features": MLFeatureValue(multiArray: multiArray)
                ])
                let output = try model.prediction(from: inputProvider)
                let durationMs = ((CFAbsoluteTimeGetCurrent() - start) * 1000.0 * 100.0).rounded() / 100.0

                guard let probDict = output.featureValue(for: "classProbability")?.dictionaryValue else {
                    return nil
                }
                var scores: [String: Double] = [:]
                for (key, value) in probDict {
                    if let keyStr = key as? String {
                        scores[keyStr] = value.doubleValue
                    }
                }
                return (scores, durationMs)
            } catch {
                return nil
            }
        }.value
    }

    // MARK: - Persistence Helpers

    private func loadPersistedState() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: samplesFileURL),
           let decoded = try? decoder.decode([TrainingSampleRecord].self, from: data) {
            self.samples = decoded
        }

        if let data = try? Data(contentsOf: metadataFileURL),
           let decoded = try? decoder.decode(TrainingModelMetadata.self, from: data) {
            self.metadata = decoded
        }

        if metadata.isTrained && FileManager.default.fileExists(atPath: updatedModelURL.path) {
            let config = MLModelConfiguration()
            config.computeUnits = .all
            if let model = try? MLModel(contentsOf: updatedModelURL, configuration: config),
               let shape = model.modelDescription.inputDescriptionsByName["features"]?.multiArrayConstraint?.shape,
               shape.first?.intValue == MultimodalFeatureVectorBuilder.totalDimensionV2 {
                self.loadedModel = model
            } else {
                // Legacy 1,552-dim model on disk: require a quick re-train on auto-migrated 1,568-dim vectors
                self.loadedModel = nil
                self.metadata.isTrained = false
            }
        } else if metadata.isTrained {
            self.metadata.isTrained = false
        }

        updateIdleStatusMessage()
    }

    private func persistSamples() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(samples) {
            try? data.write(to: samplesFileURL, options: .atomic)
        }
    }

    private func persistMetadata() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(metadata) {
            try? data.write(to: metadataFileURL, options: .atomic)
        }
    }

    private func updateIdleStatusMessage() {
        if samples.isEmpty {
            statusMessage = "学習データ未登録（2クラス以上登録して学習を実行してください）"
        } else if metadata.isTrained {
            if hasUnsyncedChanges {
                statusMessage = "学習済みモデルあり（新データ追加済み・再学習を推奨: 現在 \(distinctClassCount)クラス・\(samples.count)件）"
            } else {
                statusMessage = "学習済みモデル稼働中（\(metadata.trainedClassCount)クラス・\(metadata.sampleCount)件）"
            }
        } else if distinctClassCount < 2 {
            statusMessage = "学習データ \(samples.count)件（あと \(2 - distinctClassCount) クラス以上追加すると学習可能）"
        } else {
            statusMessage = "学習準備完了（\(distinctClassCount)クラス・\(samples.count)件）— 学習を実行できます"
        }
    }

    private func makeCompactThumbnailBase64(from jpegData: Data) -> String {
        guard let image = UIImage(data: jpegData) else {
            return jpegData.base64EncodedString()
        }
        let targetSize = CGSize(width: 96, height: 96)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let thumb = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return (thumb.jpegData(compressionQuality: 0.7) ?? jpegData).base64EncodedString()
    }
}

// MARK: - Non-MainActor Core ML Update Task Runner

private struct CoreMLUpdateOutcome: Sendable {
    let finalLoss: Double?
}

/// Runs `MLUpdateTask` entirely outside `@MainActor` so Core ML background callbacks
/// never trigger Swift 6 main-actor isolation assertions.
private enum CoreMLUpdateRunner {
    static func makeFeatureMultiArray(from vector: [Float]) throws -> MLMultiArray {
        let dim = MultimodalFeatureVectorBuilder.totalDimensionV2
        guard vector.count == dim else {
            throw MultimodalFeatureVectorError.invalidEmbeddingDimension(expected: dim, actual: vector.count)
        }
        let multiArray = try MLMultiArray(shape: [NSNumber(value: dim)], dataType: .float32)
        let ptr = multiArray.dataPointer.assumingMemoryBound(to: Float.self)
        for i in 0..<dim {
            ptr[i] = vector[i]
        }
        return multiArray
    }

    static func runUpdate(
        baseModelURL: URL,
        destinationURL: URL,
        samples: [TrainingSampleRecord],
        epochs: Int,
        learningRate: Double,
        onEpochEnd: @escaping @Sendable (Int, Double?) -> Void
    ) async throws -> CoreMLUpdateOutcome {
        try await Task.detached(priority: .userInitiated) {
            let builder = MultimodalFeatureVectorBuilder()
            var providers: [MLFeatureProvider] = []
            providers.reserveCapacity(samples.count)
            for sample in samples {
                let migratedVec = try builder.migrateToV2(
                    vector: sample.featureVector,
                    features: sample.features
                )
                let arr = try makeFeatureMultiArray(from: migratedVec)
                let provider = try MLDictionaryFeatureProvider(dictionary: [
                    "features": MLFeatureValue(multiArray: arr),
                    "materialClass": MLFeatureValue(string: sample.label.rawValue)
                ])
                providers.append(provider)
            }

            let batchProvider = MLArrayBatchProvider(array: providers)
            let miniBatchSize = max(1, min(4, samples.count))

            let configuration = MLModelConfiguration()
            configuration.computeUnits = .all
            configuration.parameters = [
                .epochs: epochs,
                .miniBatchSize: miniBatchSize,
                .learningRate: learningRate
            ]

            let stateBox = UpdateProgressStateBox()

            return try await withCheckedThrowingContinuation { continuation in
                let progressHandlers = MLUpdateProgressHandlers(
                    forEvents: [.epochEnd],
                    progressHandler: { context in
                        let epochIndex = (context.metrics[.epochIndex] as? Int ?? 0) + 1
                        let loss = context.metrics[.lossValue] as? Double
                        stateBox.record(loss: loss)
                        onEpochEnd(epochIndex, loss)
                    },
                    completionHandler: { context in
                        if let error = context.task.error {
                            continuation.resume(throwing: OnDeviceCoreMLError.trainingFailed(error.localizedDescription))
                            return
                        }
                        do {
                            let fm = FileManager.default
                            let tempURL = destinationURL
                                .deletingLastPathComponent()
                                .appendingPathComponent("MetalMaterialClassifier_tmp_\(UUID().uuidString).mlmodelc", isDirectory: true)
                            try? fm.removeItem(at: tempURL)
                            try context.model.write(to: tempURL)

                            if fm.fileExists(atPath: destinationURL.path) {
                                _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
                            } else {
                                try fm.moveItem(at: tempURL, to: destinationURL)
                            }
                            continuation.resume(returning: CoreMLUpdateOutcome(finalLoss: stateBox.lastLoss))
                        } catch {
                            continuation.resume(throwing: OnDeviceCoreMLError.trainingFailed(error.localizedDescription))
                        }
                    }
                )

                do {
                    let task = try MLUpdateTask(
                        forModelAt: baseModelURL,
                        trainingData: batchProvider,
                        configuration: configuration,
                        progressHandlers: progressHandlers
                    )
                    task.resume()
                } catch {
                    continuation.resume(throwing: OnDeviceCoreMLError.trainingFailed(error.localizedDescription))
                }
            }
        }.value
    }
}

private final class UpdateProgressStateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _lastLoss: Double?

    var lastLoss: Double? {
        lock.withLock { _lastLoss }
    }

    func record(loss: Double?) {
        lock.withLock {
            if let loss {
                _lastLoss = loss
            }
        }
    }
}
