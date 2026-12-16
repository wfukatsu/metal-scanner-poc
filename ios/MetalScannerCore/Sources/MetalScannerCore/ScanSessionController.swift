import Foundation

/// Pure state coordinator for a single scan workflow (FR-08, FR-09, FR-11, FR-13, AT-05, AT-07).
/// Designed to be driven from the iOS SwiftUI ViewModel and tested headlessly via `swift test`.
public struct ScanSessionState: Equatable, Sendable {
    public var currentScan: ScanRecord?
    /// Per-scan explicit consent flag for external AI transmission.
    /// MUST reset to `false` on every new scan or retake (FR-11, AT-07).
    public var externalAIConsentGranted: Bool = false
    public var isAnalyzingExternally: Bool = false
    public var lastErrorMessage: String? = nil

    public init(
        currentScan: ScanRecord? = nil,
        externalAIConsentGranted: Bool = false,
        isAnalyzingExternally: Bool = false,
        lastErrorMessage: String? = nil
    ) {
        self.currentScan = currentScan
        self.externalAIConsentGranted = externalAIConsentGranted
        self.isAnalyzingExternally = isAnalyzingExternally
        self.lastErrorMessage = lastErrorMessage
    }
}

public struct ScanSessionCoordinator: Sendable {
    private let classifier: LocalRuleClassifier
    private let aiClient: ExternalAIAnalyzing
    private let exporter: ScanRecordExporter

    public init(
        classifier: LocalRuleClassifier = LocalRuleClassifier(),
        aiClient: ExternalAIAnalyzing = ExternalAIClient(),
        exporter: ScanRecordExporter = ScanRecordExporter()
    ) {
        self.classifier = classifier
        self.aiClient = aiClient
        self.exporter = exporter
    }

    /// Starts a brand-new scan record from captured ROI images and extracted features.
    /// Always clears previous AI results, consent, and ground truth (FR-11, FR-13, AT-07).
    public func completeCapture(
        state: inout ScanSessionState,
        images: ScanImages,
        captureConditions: CaptureConditions,
        features: FeatureSet,
        coreMLResult: OnDeviceMLResult? = nil,
        refinedResult: PrecisionRefinementResult? = nil,
        provenance: ProvenanceRecord? = nil,
        scanId: String = UUID().uuidString.lowercased(),
        timestamp: Date = Date()
    ) -> ScanRecord {
        let localResult = classifier.classify(features: features)
        let record = ScanRecord(
            scanId: scanId,
            timestamp: timestamp,
            images: images,
            captureConditions: captureConditions,
            features: features,
            localResult: localResult,
            coreMLResult: coreMLResult,
            refinedResult: refinedResult,
            aiResult: .notRequested,
            comparison: ComparisonSummary.evaluate(local: localResult, ai: .notRequested),
            groundTruth: .unconfirmed,
            provenance: provenance
        )
        state.currentScan = record
        state.externalAIConsentGranted = false
        state.isAnalyzingExternally = false
        state.lastErrorMessage = nil
        return record
    }

    /// Resets the current scan and consent completely for retake (AT-07, FR-13).
    public func resetForRetake(state: inout ScanSessionState) {
        state.currentScan = nil
        state.externalAIConsentGranted = false
        state.isAnalyzingExternally = false
        state.lastErrorMessage = nil
    }

    /// Updates manual ground truth without mutating local or AI estimates (FR-09).
    public func setGroundTruth(
        state: inout ScanSessionState,
        materialClass: MaterialClass?,
        note: String? = nil,
        at date: Date = Date()
    ) {
        guard var scan = state.currentScan else { return }
        if let material = materialClass, material != .unknown {
            scan.groundTruth = .confirmed(material, note: note, at: date)
        } else {
            scan.groundTruth = GroundTruthRecord(
                status: .unconfirmed,
                materialClass: nil,
                note: note,
                updatedAt: date
            )
        }
        state.currentScan = scan
    }

    /// Runs external AI estimation ONLY if `state.externalAIConsentGranted == true`.
    /// Updates `aiResult` and `comparison` on the matching `scanId` without overwriting if the user has already retaken.
    public func runExternalAI(
        state: ScanSessionState,
        settings: GatewaySettings,
        authToken: String?
    ) async -> ScanSessionState {
        var nextState = state
        guard let scan = state.currentScan else {
            nextState.lastErrorMessage = "スキャン結果が存在しません。"
            return nextState
        }

        let aiResult = await aiClient.analyze(
            scan: scan,
            settings: settings,
            authToken: authToken,
            userConsented: state.externalAIConsentGranted
        )

        var updatedScan = scan
        updatedScan.aiResult = aiResult
        updatedScan.comparison = ComparisonSummary.evaluate(local: scan.localResult, ai: aiResult)
        nextState.currentScan = updatedScan
        nextState.isAnalyzingExternally = false
        if aiResult.status == .failed || aiResult.status == .refused {
            nextState.lastErrorMessage = aiResult.errorMessage
        } else {
            nextState.lastErrorMessage = nil
        }
        return nextState
    }

    public func exportCurrentScanJSON(from state: ScanSessionState) throws -> Data {
        guard let scan = state.currentScan else {
            throw ScanExportError.missingScanId
        }
        return try exporter.encode(scan)
    }
}
