import Foundation
import MetalScannerCore
import SwiftUI
import UIKit

/// Dedicated observable store for high-frequency live preview estimates so updating the HUD
/// never triggers SwiftUI re-renders on `ModeHomeView` or the top mode switcher buttons.
@MainActor
public final class LivePreviewStore: ObservableObject {
    @Published public var estimate: LivePreviewEstimate? = nil

    public init() {}
}

@MainActor
public final class ScannerAppViewModel: ObservableObject {
    @Published public var modeState = AppModeState()
    @Published public var showDiscardModeSwitchAlert = false
    @Published public var unavailableModeAlertMessage: String? = nil

    @Published public var sessionState = ScanSessionState()
    @Published public var gatewaySettings: GatewaySettings
    @Published public var isScanning = false
    @Published public var captureErrorMessage: String? = nil
    @Published public var exportFileURL: URL? = nil
    @Published public var exportStatusMessage: String? = nil
    @Published public var showSettings = false {
        didSet { syncLiveStreamingPauseState() }
    }
    @Published public var showResultSheet = false {
        didSet { syncLiveStreamingPauseState() }
    }
    @Published public var isLiveDetectionEnabled = true {
        didSet {
            if !isLiveDetectionEnabled {
                livePreviewStore.estimate = nil
                liveSmoother.reset()
            }
            syncLiveStreamingPauseState()
        }
    }
    @Published public var isCapturingTrainingSample = false
    @Published public var trainingFeedbackMessage: String? = nil
    @Published public var trainingErrorMessage: String? = nil
    @Published public var addedCurrentScanToTraining = false

    // Optional lightweight provenance fields for current capture
    @Published public var specimenIdInput: String = ""
    @Published public var surfaceConditionInput: String = ""

    public let livePreviewStore = LivePreviewStore()
    public let cameraService = CameraCaptureService()
    public let magnetometerService = MagnetometerService()
    public let mlTrainer = OnDeviceCoreMLTrainer()
    public let historyStore = RecordHistoryStore()
    public let deviceCapability = DeviceCapabilityReport.detectCurrentDevice()
    public let measureViewModel: RemainingQuantityViewModel
    public let reuseViewModel: ReuseAssessmentViewModel

    private let featureExtractor = FeatureExtractor()
    private let localClassifier = LocalRuleClassifier()
    private let liveEvaluator = LivePreviewEvaluator()
    private let precisionRefiner = PrecisionRefinementEngine()
    private let coordinator: ScanSessionCoordinator
    private let modeRouter = AppModeRouter()
    private let exporter = ScanRecordExporter()
    private let tokenStore: SecretTokenStore
    private let liveInferenceGate = LiveInferenceGate()
    private var liveSmoother = LiveScoreSmoother(alpha: 0.45)
    private var isCaptureScreenVisible = false

    private static let settingsDefaultsKey = "metal_scanner_gateway_settings_v1"

    public init(
        tokenStore: SecretTokenStore = KeychainTokenStore(),
        aiClient: ExternalAIAnalyzing = ExternalAIClient()
    ) {
        self.tokenStore = tokenStore
        self.coordinator = ScanSessionCoordinator(aiClient: aiClient)
        self.measureViewModel = RemainingQuantityViewModel(
            cameraService: self.cameraService,
            historyStore: self.historyStore,
            deviceCapability: self.deviceCapability
        )
        self.reuseViewModel = ReuseAssessmentViewModel(historyStore: self.historyStore)

        if let data = UserDefaults.standard.data(forKey: Self.settingsDefaultsKey),
           let decoded = try? JSONDecoder().decode(GatewaySettings.self, from: data) {
            self.gatewaySettings = decoded
        } else {
            self.gatewaySettings = GatewaySettings()
        }

        setupLiveFramePipeline()
    }

    // MARK: - Mode Switching & Handoff (COM-01, COM-04, COM-05, AT-02, AT-06)

    public func requestModeSwitch(to targetMode: ScannerMode) {
        modeState.hasUnsavedMeasureChanges = measureViewModel.hasUnsavedChanges
        modeState.hasUnsavedReuseChanges = reuseViewModel.hasUnsavedChanges
        let outcome = modeRouter.requestSwitch(
            to: targetMode,
            modeState: &modeState,
            identifySession: &sessionState
        )
        switch outcome {
        case .alreadyActive:
            break
        case .switched:
            showDiscardModeSwitchAlert = false
            syncLiveStreamingPauseState()
        case .requiresDiscardConfirmation:
            showDiscardModeSwitchAlert = true
        case .blockedUnavailable(_, let reason):
            unavailableModeAlertMessage = reason
        }
    }

    public func confirmDiscardAndSwitchMode() {
        let previousMode = modeState.activeMode
        _ = modeRouter.confirmDiscardAndSwitch(
            modeState: &modeState,
            identifySession: &sessionState
        )
        switch previousMode {
        case .identify:
            exportFileURL = nil
            exportStatusMessage = nil
            showResultSheet = false
        case .measure:
            measureViewModel.discardUnsavedChanges()
        case .reuse:
            reuseViewModel.discardUnsavedChanges()
        }
        showDiscardModeSwitchAlert = false
        syncLiveStreamingPauseState()
    }

    public func cancelPendingModeSwitch() {
        modeRouter.cancelPendingSwitch(modeState: &modeState)
        showDiscardModeSwitchAlert = false
    }

    /// Explicitly hands off a user-confirmed material from Identify -> Measure mode (COM-05).
    public func handoffConfirmedMaterialToMeasure(confirmedClass: MaterialClass, grade: String? = nil) throws {
        guard let scan = sessionState.currentScan else {
            throw MaterialHandoffError.unconfirmedMaterial
        }
        let payload = try MaterialHandoffPayload.fromConfirmedIdentifyScan(
            scan,
            confirmedClass: confirmedClass,
            grade: grade
        )
        historyStore.saveIdentifyScan(scan)
        _ = modeRouter.handoffConfirmedMaterial(
            payload,
            modeState: &modeState,
            identifySession: &sessionState
        )
        measureViewModel.applyHandedOffMaterial(payload)
        showResultSheet = false
        syncLiveStreamingPauseState()
    }

    public func setCaptureScreenVisible(_ visible: Bool) {
        isCaptureScreenVisible = visible
        if !visible {
            liveSmoother.reset()
        }
        syncLiveStreamingPauseState()
    }

    private func syncLiveStreamingPauseState() {
        let shouldRun = modeState.activeMode == .identify
            && isCaptureScreenVisible
            && isLiveDetectionEnabled
            && !showResultSheet
            && !showSettings
            && !isScanning
            && !isCapturingTrainingSample
        cameraService.setLiveFrameStreamingPaused(!shouldRun)
    }

    private func setupLiveFramePipeline() {
        let gate = self.liveInferenceGate
        cameraService.setLiveFrameHandler(roi: .defaultCenter, minInterval: 0.45) { [weak self] roiImage in
            guard gate.tryEnter() else { return }
            Task { @MainActor [weak self] in
                defer { gate.leave() }
                guard let self else { return }
                await self.processLivePreviewFrame(roiImage)
            }
        }
        syncLiveStreamingPauseState()
    }

    private func processLivePreviewFrame(_ roiImage: CGImage) async {
        guard isCaptureScreenVisible,
              isLiveDetectionEnabled,
              !showResultSheet,
              !showSettings,
              !isScanning,
              !isCapturingTrainingSample else {
            return
        }

        let extractor = self.featureExtractor
        let start = CFAbsoluteTimeGetCurrent()
        let featuresOpt: FeatureSet? = await Task.detached(priority: .utility) {
            try? extractor.extractFeatures(
                ambientROI: roiImage,
                flashROI: roiImage,
                magneticField: .unavailable(reason: "リアルタイムプレビュー中は磁気未計測")
            )
        }.value

        guard let features = featuresOpt else { return }

        // If on-device Core ML (NPU) model is trained, run live NPU inference with temporal smoothing
        if let npuOut = await mlTrainer.predictLiveAmbientScores(
            ambientROI: roiImage,
            ambientFeatures: features
        ) {
            let smoothed = liveSmoother.update(with: npuOut.scores)
            let estimate = liveEvaluator.evaluateFromCoreMLScores(
                classScores: smoothed,
                ambientStats: features.ambient,
                inferenceDurationMs: npuOut.durationMs
            )
            self.livePreviewStore.estimate = estimate
        } else {
            let durationMs = ((CFAbsoluteTimeGetCurrent() - start) * 1000.0 * 100.0).rounded() / 100.0
            let rawEstimate = liveEvaluator.evaluateOpticalHeuristic(
                ambientStats: features.ambient,
                inferenceDurationMs: durationMs
            )
            if !rawEstimate.topCandidates.isEmpty && rawEstimate.predictedClass != .unknown {
                var scoreMap: [String: Double] = [:]
                for c in rawEstimate.topCandidates {
                    scoreMap[c.materialClass.rawValue] = c.score
                }
                let smoothed = liveSmoother.update(with: scoreMap)
                let smoothedCandidates = smoothed
                    .compactMap { k, v -> ScoredMaterialCandidate? in
                        guard let m = MaterialClass(rawValue: k) else { return nil }
                        return ScoredMaterialCandidate(materialClass: m, score: v)
                    }
                    .sorted { $0.score > $1.score }
                    .prefix(3)
                    .map { $0 }
                let smoothedTop = smoothedCandidates.first?.score ?? rawEstimate.score
                self.livePreviewStore.estimate = LivePreviewEstimate(
                    predictedClass: rawEstimate.predictedClass,
                    score: smoothedTop,
                    topCandidates: smoothedCandidates,
                    source: rawEstimate.source,
                    inferenceDurationMs: durationMs,
                    hintText: rawEstimate.hintText
                )
            } else {
                liveSmoother.reset()
                self.livePreviewStore.estimate = rawEstimate
            }
        }
    }

    public func loadSavedToken() -> String {
        tokenStore.loadToken() ?? ""
    }

    public func saveSettings(urlString: String, token: String, allowInsecureLocalhost: Bool) throws {
        var updated = gatewaySettings
        updated.baseURLString = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.allowInsecureLocalhost = allowInsecureLocalhost
        self.gatewaySettings = updated

        if let encoded = try? JSONEncoder().encode(updated) {
            UserDefaults.standard.set(encoded, forKey: Self.settingsDefaultsKey)
        }
        try tokenStore.saveToken(token)
    }

    /// Executes a complete scan: magnetometer read -> ambient + flash dual capture ->
    /// feature extraction -> offline local rule-based classification (FR-02..FR-06, NFR-01).
    public func performScan() async {
        guard !isScanning else { return }
        let liveSnapshotBeforeFlash = self.livePreviewStore.estimate
        isScanning = true
        syncLiveStreamingPauseState()
        captureErrorMessage = nil
        exportFileURL = nil
        exportStatusMessage = nil
        addedCurrentScanToTraining = false

        // Always reset previous scan state & consent before starting a new scan (FR-11, FR-13, AT-07)
        coordinator.resetForRetake(state: &sessionState)

        defer {
            isScanning = false
            syncLiveStreamingPauseState()
        }

        do {
            // 1. Sample magnetometer near specimen (never blocks or fails the whole scan if unavailable)
            let magReading = await magnetometerService.sampleForCurrentScan()

            // 2. Capture ambient + flash pair and crop central ROI
            let capture = try await cameraService.captureAmbientAndFlashPair(roi: .defaultCenter)

            // 3. Extract deterministic ROI features
            let features = try featureExtractor.extractFeatures(
                ambientROI: capture.ambientROIImage,
                flashROI: capture.flashROIImage,
                magneticField: magReading
            )

            let images = ScanImages(
                ambientROIImageBase64: capture.ambientROIJPegData.base64EncodedString(),
                flashROIImageBase64: capture.flashROIJPegData.base64EncodedString(),
                imageFormat: "jpeg",
                width: capture.width,
                height: capture.height,
                roiNormalized: capture.roi
            )

            let provenance = ProvenanceRecord(
                specimenId: emptyToNil(specimenIdInput),
                lotId: nil,
                verificationMethod: nil,
                surfaceCondition: emptyToNil(surfaceConditionInput),
                deviceModel: UIDevice.current.model,
                osVersion: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
                appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
            )

            // 4. On-device Core ML / NPU inference with full ambient + flash + magnetic features
            let coreMLResult = await mlTrainer.predict(
                ambientROI: capture.ambientROIImage,
                flashROI: capture.flashROIImage,
                features: features
            )

            // 5. Precision flash + magnetic refinement over live ambient preview
            let localPreview = localClassifier.classify(features: features)
            let refinedResult = precisionRefiner.refine(
                features: features,
                captureConditions: capture.conditions,
                localResult: localPreview,
                coreMLResult: coreMLResult,
                liveEstimateBeforeFlash: liveSnapshotBeforeFlash
            )

            // 6. Local offline rule-based classification & state transition
            let savedRecord = coordinator.completeCapture(
                state: &sessionState,
                images: images,
                captureConditions: capture.conditions,
                features: features,
                coreMLResult: coreMLResult,
                refinedResult: refinedResult,
                provenance: provenance
            )
            historyStore.saveIdentifyScan(savedRecord)
            modeState.hasUnsavedIdentifyChanges = false
            showResultSheet = true
        } catch {
            captureErrorMessage = error.localizedDescription
        }
    }

    /// Runs external multimodal AI ONLY when explicit per-scan consent is granted (FR-07, FR-11, AT-05).
    public func runExternalAIAnalysis() async {
        guard let targetScanId = sessionState.currentScan?.scanId else { return }
        guard !sessionState.isAnalyzingExternally else { return }

        sessionState.isAnalyzingExternally = true
        let snapshot = sessionState
        let token = tokenStore.loadToken()

        let updatedState = await coordinator.runExternalAI(
            state: snapshot,
            settings: gatewaySettings,
            authToken: token
        )

        // Guard against race if user tapped Retake while request was in flight (FR-13)
        guard sessionState.currentScan?.scanId == targetScanId else {
            return
        }
        sessionState = updatedState
        if let updatedScan = updatedState.currentScan {
            historyStore.saveIdentifyScan(updatedScan)
        }
    }

    public func updateGroundTruth(materialClass: MaterialClass?, note: String?) {
        coordinator.setGroundTruth(
            state: &sessionState,
            materialClass: materialClass,
            note: emptyToNil(note ?? "")
        )
        if let updated = sessionState.currentScan {
            historyStore.saveIdentifyScan(updated)
        }
        exportFileURL = nil
    }

    public func prepareJSONExport() {
        guard let scan = sessionState.currentScan else { return }
        do {
            let data = try exporter.encode(scan)
            // Verify round-trip integrity before exposing file for sharing (AT-08)
            _ = try exporter.decode(from: data)

            let filename = exporter.defaultFilename(for: scan)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
            try data.write(to: url, options: .atomic)
            self.exportFileURL = url
            self.exportStatusMessage = "JSONを作成しました（\(filename)）"
        } catch {
            self.exportFileURL = nil
            self.exportStatusMessage = "JSONエクスポートに失敗しました: \(error.localizedDescription)"
        }
    }

    /// Resets scan results, external AI result, consent, and export artifacts for retake (AT-07, FR-13).
    public func retakeScan() {
        coordinator.resetForRetake(state: &sessionState)
        exportFileURL = nil
        exportStatusMessage = nil
        captureErrorMessage = nil
        addedCurrentScanToTraining = false
        showResultSheet = false
    }

    /// Captures a labeled ambient + flash specimen pair in Learning Mode, extracts NPU FeaturePrint
    /// + sensor features, and appends it to the persistent on-device training dataset.
    public func captureTrainingSample(label: MaterialClass) async {
        guard !isScanning && !isCapturingTrainingSample else { return }
        isCapturingTrainingSample = true
        trainingErrorMessage = nil
        trainingFeedbackMessage = nil
        defer { isCapturingTrainingSample = false }

        do {
            let magReading = await magnetometerService.sampleForCurrentScan()
            let capture = try await cameraService.captureAmbientAndFlashPair(roi: .defaultCenter)
            let features = try featureExtractor.extractFeatures(
                ambientROI: capture.ambientROIImage,
                flashROI: capture.flashROIImage,
                magneticField: magReading
            )

            let record = try await mlTrainer.addSample(
                label: label,
                ambientROI: capture.ambientROIImage,
                flashROI: capture.flashROIImage,
                ambientJPEG: capture.ambientROIJPegData,
                flashJPEG: capture.flashROIJPegData,
                features: features,
                specimenId: emptyToNil(specimenIdInput),
                surfaceCondition: emptyToNil(surfaceConditionInput)
            )
            trainingFeedbackMessage = "「\(record.label.displayNameJa)」の学習データを登録しました（計 \(mlTrainer.samples.count) 件）。"
        } catch {
            trainingErrorMessage = error.localizedDescription
        }
    }

    /// Adds the currently displayed scan record to the on-device training dataset using its confirmed label.
    public func addCurrentScanToTrainingDataset(label: MaterialClass) async {
        guard let scan = sessionState.currentScan else { return }
        guard !isCapturingTrainingSample else { return }
        isCapturingTrainingSample = true
        trainingErrorMessage = nil
        defer { isCapturingTrainingSample = false }

        do {
            _ = try await mlTrainer.addSample(from: scan, label: label)
            addedCurrentScanToTraining = true
            trainingFeedbackMessage = "スキャン結果を「\(label.displayNameJa)」の学習データへ追加しました（計 \(mlTrainer.samples.count) 件）。"
        } catch {
            trainingErrorMessage = error.localizedDescription
        }
    }

    /// Executes Core ML `MLUpdateTask` on-device training with `computeUnits = .all`.
    public func trainOnDeviceModel(epochs: Int) async {
        trainingErrorMessage = nil
        trainingFeedbackMessage = nil
        do {
            try await mlTrainer.trainModel(epochs: epochs)
            trainingFeedbackMessage = mlTrainer.statusMessage
        } catch {
            trainingErrorMessage = error.localizedDescription
        }
    }

    private func emptyToNil(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private final class LiveInferenceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false

    func tryEnter() -> Bool {
        lock.withLock {
            guard !busy else { return false }
            busy = true
            return true
        }
    }

    func leave() {
        lock.withLock {
            busy = false
        }
    }
}
