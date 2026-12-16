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
    @Published public var showCalibrationSheet = false {
        didSet { syncLiveStreamingPauseState() }
    }
    @Published public var showMultiAngleSheet = false {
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
    @Published public var lightingEnvIdInput: String = ""
    @Published public var alloyGradeInput: String = ""

    /// Toggle between standard 35% ROI and compact 18% ROI for small specimens (coins, fasteners).
    @Published public var useSmallSpecimenROI: Bool = false {
        didSet {
            setupLiveFramePipeline()
        }
    }

    public var activeROIRect: ROIRectNormalized {
        useSmallSpecimenROI ? .smallCenter : .defaultCenter
    }

    public func setCameraZoomFactor(_ factor: CGFloat) {
        cameraService.setZoomFactor(factor)
        setupLiveFramePipeline()
    }

    // Multi-angle BRDF session state (Issue #3)
    @Published public private(set) var multiAngleObservations: [AngleObservation] = []
    @Published public private(set) var lastMultiAngleSummary: MultiAngleBRDFSummary? = nil
    private var pendingMultiAngleDNGs: [(filename: String, data: Data)] = []

    public let livePreviewStore = LivePreviewStore()
    public let cameraService = CameraCaptureService()
    public let magnetometerService = MagnetometerService()
    public let colorCalibrationService = ColorCalibrationService()
    public let attitudeService = DeviceAttitudeService()
    public let mlTrainer = OnDeviceCoreMLTrainer()
    public let historyStore = RecordHistoryStore()
    public let deviceCapability = DeviceCapabilityReport.detectCurrentDevice()
    public let measureViewModel: RemainingQuantityViewModel
    public let reuseViewModel: ReuseAssessmentViewModel

    private let featureExtractor = FeatureExtractor()
    private let brdfAnalyzer = MultiAngleBRDFAnalyzer()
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
            && !showCalibrationSheet
            && !showMultiAngleSheet
            && !isScanning
            && !isCapturingTrainingSample
        cameraService.setLiveFrameStreamingPaused(!shouldRun)
    }

    private func setupLiveFramePipeline() {
        let gate = self.liveInferenceGate
        let sensorROI = activeROIRect.scaledForUncroppedSensor(zoomFactor: Double(cameraService.zoomFactor))
        cameraService.setLiveFrameHandler(roi: sensorROI, minInterval: 0.45) { [weak self] roiImage in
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
            let capture = try await cameraService.captureAmbientAndFlashPair(roi: activeROIRect)

            // 3. Extract deterministic ROI features (+ linear RAW / calibrated CIE L*a*b* when Bayer RAW succeeded)
            let rawRadiometric: RawRadiometricFeatureSet?
            if let ambLinear = capture.ambientLinearROI, let flLinear = capture.flashLinearROI {
                rawRadiometric = try? featureExtractor.extractRawRadiometricFeatures(
                    ambientLinear: ambLinear,
                    flashLinear: flLinear,
                    ambientMeta: capture.ambientExposureMeta,
                    flashMeta: capture.flashExposureMeta,
                    calibration: colorCalibrationService.activeProfile
                )
            } else {
                rawRadiometric = nil
            }

            let brdfSummary = multiAngleObservations.count >= 2
                ? brdfAnalyzer.summarize(observations: multiAngleObservations)
                : nil

            let features = try featureExtractor.extractFeatures(
                ambientROI: capture.ambientROIImage,
                flashROI: capture.flashROIImage,
                magneticField: magReading,
                rawRadiometric: rawRadiometric,
                multiAngleBRDF: brdfSummary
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
                appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0",
                lightingEnvId: emptyToNil(lightingEnvIdInput),
                calibrationId: colorCalibrationService.activeProfile?.profileId,
                alloyGrade: emptyToNil(alloyGradeInput)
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
            if let ambDNG = capture.ambientDNGData, let flDNG = capture.flashDNGData {
                persistRawDatasetBundle(scan: savedRecord, ambientDNG: ambDNG, flashDNG: flDNG)
            }
            modeState.hasUnsavedIdentifyChanges = false
            showResultSheet = true
        } catch {
            captureErrorMessage = error.localizedDescription
        }
    }

    // MARK: - On-Device ColorChecker Calibration (Issue #2)

    /// Captures the 24-patch ColorChecker inside `chartROI` (preferring Bayer RAW linear decoding,
    /// with deterministic sRGB->linear fallback on non-RAW devices) and fits a persisted RPCC / CCM profile.
    @discardableResult
    public func captureAndCalibrateColorChecker(
        chartROI: ROIRectNormalized,
        modelType: ColorCorrectionModelType = .rootPolynomialDegree2,
        illuminationMode: IlluminationMode = .torchPulse
    ) async throws -> ColorCalibrationProfile {
        guard !isScanning else {
            throw CameraCaptureError.captureInProgress
        }
        isScanning = true
        syncLiveStreamingPauseState()
        defer {
            isScanning = false
            syncLiveStreamingPauseState()
        }

        let capture = try await cameraService.captureAmbientAndFlashPair(
            roi: chartROI,
            illuminationMode: illuminationMode
        )

        let linearChart: LinearRGBImageBuffer
        if illuminationMode == .ambientOnly, let ambLinear = capture.ambientLinearROI {
            linearChart = ambLinear
        } else if let flLinear = capture.flashLinearROI {
            linearChart = flLinear
        } else if let ambLinear = capture.ambientLinearROI {
            linearChart = ambLinear
        } else {
            // Fallback for devices/simulators without Bayer RAW: inverse-sRGB linearize the cropped ROI
            let srgbBuf = try featureExtractor.makeRGBABuffer(
                from: illuminationMode == .ambientOnly ? capture.ambientROIImage : capture.flashROIImage,
                maxDimension: 256
            )
            let colorimetry = ColorimetryEngine()
            var pixels: [LinearRGBPixel] = []
            pixels.reserveCapacity(srgbBuf.width * srgbBuf.height)
            var idx = 0
            while idx < srgbBuf.bytes.count {
                let rByte = srgbBuf.bytes[idx]
                let gByte = srgbBuf.bytes[idx + 1]
                let bByte = srgbBuf.bytes[idx + 2]
                let sat = (rByte >= 250 && gByte >= 250 && bByte >= 250)
                pixels.append(
                    LinearRGBPixel(
                        r: colorimetry.sRGBToLinear(Double(rByte) / 255.0),
                        g: colorimetry.sRGBToLinear(Double(gByte) / 255.0),
                        b: colorimetry.sRGBToLinear(Double(bByte) / 255.0),
                        isSaturated: sat
                    )
                )
                idx += 4
            }
            linearChart = try LinearRGBImageBuffer(width: srgbBuf.width, height: srgbBuf.height, pixels: pixels)
        }

        return try colorCalibrationService.calibrateFromRectifiedChart(
            linearChartImage: linearChart,
            modelType: modelType,
            ridgeLambda: 1e-4,
            illuminationMode: illuminationMode,
            lightingEnvId: emptyToNil(lightingEnvIdInput)
        )
    }

    /// Captures a single neutral white paper / gray card in the central ROI using ambient + Torch RAW
    /// and fits a persisted 1-point white-reference calibration profile (Exp 2).
    @discardableResult
    public func captureAndCalibrateWhiteReference(
        illuminationMode: IlluminationMode = .torchPulse
    ) async throws -> ColorCalibrationProfile {
        guard !isScanning else {
            throw CameraCaptureError.captureInProgress
        }
        isScanning = true
        syncLiveStreamingPauseState()
        defer {
            isScanning = false
            syncLiveStreamingPauseState()
        }

        let capture = try await cameraService.captureAmbientAndFlashPair(
            roi: .defaultCenter,
            illuminationMode: illuminationMode
        )

        guard let ambLinear = capture.ambientLinearROI,
              let flLinear = capture.flashLinearROI else {
            throw ColorCalibrationError.insufficientWhiteReferenceSignal
        }

        return try colorCalibrationService.calibrateFromWhiteReferenceDelta(
            ambientLinear: ambLinear,
            flashLinear: flLinear,
            ambientMeta: capture.ambientExposureMeta,
            flashMeta: capture.flashExposureMeta,
            illuminationMode: illuminationMode,
            lightingEnvId: emptyToNil(lightingEnvIdInput)
        )
    }

    // MARK: - Multi-Angle BRDF Capture Session (Issue #3)

    public func resetMultiAngleSession() {
        multiAngleObservations.removeAll()
        pendingMultiAngleDNGs.removeAll()
        lastMultiAngleSummary = nil
    }

    /// Captures a single angle observation (e.g. 15° / 30° / 45°) in Bayer RAW and updates the BRDF summary.
    public func captureMultiAngleObservation(
        targetAngle: StandardCaptureAngle,
        azimuthDeg: Double = 0.0
    ) async {
        guard !isScanning else { return }
        isScanning = true
        syncLiveStreamingPauseState()
        defer {
            isScanning = false
            syncLiveStreamingPauseState()
        }

        do {
            let capture = try await cameraService.captureAmbientAndFlashPair(roi: activeROIRect)
            guard let ambLinear = capture.ambientLinearROI, let flLinear = capture.flashLinearROI else {
                captureErrorMessage = "複数角度BRDF計測には Bayer RAW 取得対応端末が必要です。"
                return
            }

            let rawFeat = try featureExtractor.extractRawRadiometricFeatures(
                ambientLinear: ambLinear,
                flashLinear: flLinear,
                ambientMeta: capture.ambientExposureMeta,
                flashMeta: capture.flashExposureMeta,
                calibration: colorCalibrationService.activeProfile
            )
            let anisotropy = brdfAnalyzer.computeStructureTensorAnisotropy(from: ambLinear)
            let tag = "angle\(Int(targetAngle.rawValue))_az\(Int(azimuthDeg))"
            let ambFile = capture.ambientDNGData != nil ? "\(tag)_ambient.dng" : nil
            let flFile = capture.flashDNGData != nil ? "\(tag)_flash.dng" : nil

            if let ambFile, let data = capture.ambientDNGData {
                pendingMultiAngleDNGs.append((ambFile, data))
            }
            if let flFile, let data = capture.flashDNGData {
                pendingMultiAngleDNGs.append((flFile, data))
            }

            let obs = AngleObservation(
                targetAngleDeg: targetAngle.rawValue,
                measuredTiltDeg: attitudeService.isAvailable ? attitudeService.currentTiltDeg : targetAngle.rawValue,
                azimuthDeg: azimuthDeg,
                distanceMeters: nil,
                linearFlashDelta: rawFeat.linearFlashDelta,
                ambientLab: rawFeat.ambientLab ?? ColorimetryEngine().computeRobustLabStats(from: ambLinear),
                flashOnlyLab: rawFeat.flashOnlyLab,
                structureTensorAnisotropy: anisotropy,
                ambientDNGFilename: ambFile,
                flashDNGFilename: flFile
            )
            multiAngleObservations.append(obs)
            lastMultiAngleSummary = brdfAnalyzer.summarize(observations: multiAngleObservations)
        } catch {
            captureErrorMessage = error.localizedDescription
        }
    }

    private func persistRawDatasetBundle(scan: ScanRecord, ambientDNG: Data, flashDNG: Data) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = docs
            .appendingPathComponent("MetalScannerDatasets", isDirectory: true)
            .appendingPathComponent("scan_\(scan.scanId)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? ambientDNG.write(to: folder.appendingPathComponent("ambient.dng"), options: [.atomic])
        try? flashDNG.write(to: folder.appendingPathComponent("flash.dng"), options: [.atomic])
        for item in pendingMultiAngleDNGs {
            try? item.data.write(to: folder.appendingPathComponent(item.filename), options: [.atomic])
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let metaData = try? encoder.encode(scan) {
            try? metaData.write(to: folder.appendingPathComponent("metadata.json"), options: [.atomic])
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
            let capture = try await cameraService.captureAmbientAndFlashPair(roi: activeROIRect)
            let rawRadiometric: RawRadiometricFeatureSet?
            if let ambLinear = capture.ambientLinearROI, let flLinear = capture.flashLinearROI {
                rawRadiometric = try? featureExtractor.extractRawRadiometricFeatures(
                    ambientLinear: ambLinear,
                    flashLinear: flLinear,
                    ambientMeta: capture.ambientExposureMeta,
                    flashMeta: capture.flashExposureMeta,
                    calibration: colorCalibrationService.activeProfile
                )
            } else {
                rawRadiometric = nil
            }
            let features = try featureExtractor.extractFeatures(
                ambientROI: capture.ambientROIImage,
                flashROI: capture.flashROIImage,
                magneticField: magReading,
                rawRadiometric: rawRadiometric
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
