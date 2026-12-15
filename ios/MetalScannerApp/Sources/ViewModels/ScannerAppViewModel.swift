import Foundation
import MetalScannerCore
import SwiftUI
import UIKit

@MainActor
public final class ScannerAppViewModel: ObservableObject {
    @Published public var sessionState = ScanSessionState()
    @Published public var gatewaySettings: GatewaySettings
    @Published public var isScanning = false
    @Published public var captureErrorMessage: String? = nil
    @Published public var exportFileURL: URL? = nil
    @Published public var exportStatusMessage: String? = nil
    @Published public var showSettings = false
    @Published public var showResultSheet = false

    // Optional lightweight provenance fields for current capture
    @Published public var specimenIdInput: String = ""
    @Published public var surfaceConditionInput: String = ""

    public let cameraService = CameraCaptureService()
    public let magnetometerService = MagnetometerService()

    private let featureExtractor = FeatureExtractor()
    private let coordinator: ScanSessionCoordinator
    private let exporter = ScanRecordExporter()
    private let tokenStore: SecretTokenStore

    private static let settingsDefaultsKey = "metal_scanner_gateway_settings_v1"

    public init(
        tokenStore: SecretTokenStore = KeychainTokenStore(),
        aiClient: ExternalAIAnalyzing = ExternalAIClient()
    ) {
        self.tokenStore = tokenStore
        self.coordinator = ScanSessionCoordinator(aiClient: aiClient)

        if let data = UserDefaults.standard.data(forKey: Self.settingsDefaultsKey),
           let decoded = try? JSONDecoder().decode(GatewaySettings.self, from: data) {
            self.gatewaySettings = decoded
        } else {
            self.gatewaySettings = GatewaySettings()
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
        isScanning = true
        captureErrorMessage = nil
        exportFileURL = nil
        exportStatusMessage = nil

        // Always reset previous scan state & consent before starting a new scan (FR-11, FR-13, AT-07)
        coordinator.resetForRetake(state: &sessionState)

        defer { isScanning = false }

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

            // 4. Local offline rule-based classification & state transition
            _ = coordinator.completeCapture(
                state: &sessionState,
                images: images,
                captureConditions: capture.conditions,
                features: features,
                provenance: provenance
            )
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
    }

    public func updateGroundTruth(materialClass: MaterialClass?, note: String?) {
        coordinator.setGroundTruth(
            state: &sessionState,
            materialClass: materialClass,
            note: emptyToNil(note ?? "")
        )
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
        showResultSheet = false
    }

    private func emptyToNil(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
