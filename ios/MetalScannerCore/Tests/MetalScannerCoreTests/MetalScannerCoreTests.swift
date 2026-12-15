import Foundation
import Testing
@testable import MetalScannerCore

final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _callCount = 0
    private var _lastRequest: URLRequest?
    private let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    var callCount: Int {
        lock.withLock { _callCount }
    }

    var lastRequest: URLRequest? {
        lock.withLock { _lastRequest }
    }

    private func recordCall(_ request: URLRequest) {
        lock.withLock {
            _callCount += 1
            _lastRequest = request
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        recordCall(request)
        return try await handler(request)
    }
}

private func makeSampleImages() -> ScanImages {
    let dummyAmbient = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]).base64EncodedString()
    let dummyFlash = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x11]).base64EncodedString()
    return ScanImages(
        ambientROIImageBase64: dummyAmbient,
        flashROIImageBase64: dummyFlash,
        imageFormat: "jpeg",
        width: 16,
        height: 16,
        roiNormalized: .defaultCenter
    )
}

private func makeDefaultConditions(flashSupported: Bool = true) -> CaptureConditions {
    CaptureConditions(
        exposureLock: .locked,
        whiteBalanceLock: .locked,
        focusLock: .locked,
        flashSupported: flashSupported,
        flashFired: flashSupported,
        constraints: flashSupported ? [] : ["フラッシュ非対応端末のため、2枚目もフラッシュなしで撮影しました。"]
    )
}

// MARK: - FR-04 Feature Extraction Tests

@Test("FR-04: Feature extraction is deterministic and does not label flash delta as physical reflectance")
func testDeterministicFeatureExtraction() throws {
    let extractor = FeatureExtractor()
    let ambient = try RGBAImageBuffer.solid(width: 8, height: 8, r: 180, g: 110, b: 80)
    let flash = try RGBAImageBuffer.solid(width: 8, height: 8, r: 215, g: 135, b: 95)

    let first = try extractor.extractFeatures(ambient: ambient, flash: flash, magneticField: .notMeasured())
    let second = try extractor.extractFeatures(ambient: ambient, flash: flash, magneticField: .notMeasured())

    #expect(first == second)
    #expect(first.ambient.pixelCount == 64)
    #expect(first.flashDelta.luminanceDelta > 0)
    #expect(first.flashDelta.measurementNote.contains("物理的な反射率ではありません"))
    #expect(first.magneticField.deltaMicroTesla == nil)
}

@Test("FR-04: Clipped white ratio accurately detects saturated pixels")
func testClippedWhiteRatio() throws {
    let extractor = FeatureExtractor(clippedWhiteThreshold: 250)
    let white = try RGBAImageBuffer.solid(width: 4, height: 4, r: 255, g: 255, b: 255)
    let stats = try extractor.computeStats(from: white)
    #expect(stats.clippedWhiteRatio == 1.0)
    #expect(stats.meanLuminance == 1.0)
}

// MARK: - AT-03 / FR-05 / FR-06 Local Rule Classifier Tests

@Test("AT-03: Synthetic copper features classify as copper offline within 1 second")
func testCopperClassification() throws {
    let extractor = FeatureExtractor()
    let classifier = LocalRuleClassifier()

    // Warm reddish-orange copper appearance (~18 deg hue)
    let ambient = try RGBAImageBuffer.solid(r: 185, g: 110, b: 78)
    let flash = try RGBAImageBuffer.solid(r: 220, g: 135, b: 96)
    let features = try extractor.extractFeatures(
        ambient: ambient,
        flash: flash,
        magneticField: .measured(baseline: 45.0, specimen: 46.2)
    )

    let result = classifier.classify(features: features)
    #expect(result.status == .succeeded)
    #expect(result.predictedClass == .copper)
    #expect(result.inferenceDurationMs < 1000.0)
    #expect(!result.disclaimer.isEmpty)
}

@Test("AT-03: Synthetic brass features classify as brass offline")
func testBrassClassification() throws {
    let extractor = FeatureExtractor()
    let classifier = LocalRuleClassifier()

    // Warm yellow-gold brass appearance (~46 deg hue)
    let ambient = try RGBAImageBuffer.solid(r: 195, g: 170, b: 85)
    let flash = try RGBAImageBuffer.solid(r: 225, g: 198, b: 105)
    let features = try extractor.extractFeatures(
        ambient: ambient,
        flash: flash,
        magneticField: .unavailable(reason: "シミュレータ")
    )

    let result = classifier.classify(features: features)
    #expect(result.predictedClass == .brass)
    #expect(result.candidateClasses.contains(.brass))
}

@Test("AT-03 / FR-06: Silvery metallic appearance is withheld as unknown (not forcibly classified)")
func testSilveryMetalWithheld() throws {
    let extractor = FeatureExtractor()
    let classifier = LocalRuleClassifier()

    let ambient = try RGBAImageBuffer.solid(r: 160, g: 162, b: 166)
    let flash = try RGBAImageBuffer.solid(r: 205, g: 208, b: 212)
    let features = try extractor.extractFeatures(
        ambient: ambient,
        flash: flash,
        magneticField: .notMeasured()
    )

    let result = classifier.classify(features: features)
    #expect(result.predictedClass == .unknown)
    #expect(result.candidateClasses.contains(.stainless))
    #expect(result.candidateClasses.contains(.aluminum))
}

@Test("FR-05: Strong magnetic delta alone never forces material classification on silvery surface")
func testMagneticDeltaAloneDoesNotClassify() throws {
    let extractor = FeatureExtractor()
    let classifier = LocalRuleClassifier()

    let ambient = try RGBAImageBuffer.solid(r: 145, g: 148, b: 150)
    let flash = try RGBAImageBuffer.solid(r: 190, g: 193, b: 196)
    let features = try extractor.extractFeatures(
        ambient: ambient,
        flash: flash,
        magneticField: .measured(baseline: 45.0, specimen: 130.0)
    )

    let result = classifier.classify(features: features)
    #expect(result.predictedClass == .unknown)
    #expect(result.candidateClasses.contains(.carbonSteel))
    #expect(result.candidateClasses.contains(.stainless))
}

@Test("FR-06: Severe white clipping produces unknown")
func testSevereClippingProducesUnknown() throws {
    let extractor = FeatureExtractor()
    let classifier = LocalRuleClassifier()

    let clipped = try RGBAImageBuffer.solid(r: 254, g: 254, b: 254)
    let features = try extractor.extractFeatures(
        ambient: clipped,
        flash: clipped,
        magneticField: .notMeasured()
    )

    let result = classifier.classify(features: features)
    #expect(result.predictedClass == .unknown)
}

// MARK: - AT-05 / AT-06 / AT-07 External AI Consent, Errors & Retake Reset Tests

@Test("AT-05: No network request is sent before explicit user consent")
func testNoNetworkRequestWithoutConsent() async throws {
    let transport = MockHTTPTransport { _ in
        Issue.record("Transport must NOT be invoked when userConsented is false")
        throw URLError(.cancelled)
    }
    let client = ExternalAIClient(transport: transport)
    let coordinator = ScanSessionCoordinator(aiClient: client)

    let extractor = FeatureExtractor()
    let copper = try RGBAImageBuffer.solid(r: 185, g: 110, b: 78)
    let features = try extractor.extractFeatures(ambient: copper, flash: copper, magneticField: .notMeasured())

    var state = ScanSessionState()
    _ = coordinator.completeCapture(
        state: &state,
        images: makeSampleImages(),
        captureConditions: makeDefaultConditions(),
        features: features
    )
    #expect(state.externalAIConsentGranted == false)

    let settings = GatewaySettings(baseURLString: "https://gateway.example.internal")
    let updated = await coordinator.runExternalAI(state: state, settings: settings, authToken: "secret-token")

    #expect(transport.callCount == 0)
    #expect(updated.currentScan?.aiResult.status == .failed)
    #expect(updated.currentScan?.aiResult.errorCode == .consentRequired)
}

@Test("AT-06: External AI handles success, 401 unauthorized, disconnect, malformed JSON, and model refusal")
func testExternalAIResponsesAndErrors() async throws {
    let extractor = FeatureExtractor()
    let copper = try RGBAImageBuffer.solid(r: 185, g: 110, b: 78)
    let features = try extractor.extractFeatures(ambient: copper, flash: copper, magneticField: .notMeasured())
    let settings = GatewaySettings(baseURLString: "https://gateway.example.internal")
    let url = URL(string: "https://gateway.example.internal/v1/analyze")!

    func makeBaseScan() -> ScanRecord {
        let local = LocalRuleClassifier().classify(features: features)
        return ScanRecord(
            images: makeSampleImages(),
            captureConditions: makeDefaultConditions(),
            features: features,
            localResult: local
        )
    }

    // 1. Valid structured response
    do {
        let body = """
        {
          "status": "succeeded",
          "predicted_class": "copper",
          "rationale": "赤橙色の光沢とフラッシュ時の色調維持から銅の外観候補と推定します。",
          "observed_cues": ["赤橙色光沢", "低磁場差"],
          "model": "gpt-4.1-mini"
        }
        """.data(using: .utf8)!
        let transport = MockHTTPTransport { req in
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (body, resp)
        }
        let client = ExternalAIClient(transport: transport)
        let result = await client.analyze(scan: makeBaseScan(), settings: settings, authToken: "test-token", userConsented: true)
        #expect(result.status == .succeeded)
        #expect(result.predictedClass == .copper)
        #expect(result.model == "gpt-4.1-mini")
        let comp = ComparisonSummary.evaluate(local: makeBaseScan().localResult, ai: result)
        #expect(comp.status == .matched)
    }

    // 2. Unauthorized (401)
    do {
        let transport = MockHTTPTransport { _ in
            let resp = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (Data(), resp)
        }
        let result = await ExternalAIClient(transport: transport)
            .analyze(scan: makeBaseScan(), settings: settings, authToken: "bad-token", userConsented: true)
        #expect(result.status == .failed)
        #expect(result.errorCode == .unauthorized)
    }

    // 3. Network disconnect
    do {
        let transport = MockHTTPTransport { _ in
            throw URLError(.notConnectedToInternet)
        }
        let result = await ExternalAIClient(transport: transport)
            .analyze(scan: makeBaseScan(), settings: settings, authToken: "test-token", userConsented: true)
        #expect(result.status == .failed)
        #expect(result.errorCode == .networkError)
    }

    // 4. Malformed JSON / invalid class
    do {
        let badBody = #"{"status":"succeeded","predicted_class":"gold_24k","rationale":"invalid"}"#.data(using: .utf8)!
        let transport = MockHTTPTransport { _ in
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (badBody, resp)
        }
        let result = await ExternalAIClient(transport: transport)
            .analyze(scan: makeBaseScan(), settings: settings, authToken: "test-token", userConsented: true)
        #expect(result.status == .failed)
        #expect(result.errorCode == .invalidResponse)
    }

    // 5. Model refusal
    do {
        let refusalBody = """
        {
          "status": "refused",
          "predicted_class": "unknown",
          "refusal_reason": "画像から安全に判定できないため拒否しました。",
          "model": "gpt-4.1-mini"
        }
        """.data(using: .utf8)!
        let transport = MockHTTPTransport { _ in
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (refusalBody, resp)
        }
        let result = await ExternalAIClient(transport: transport)
            .analyze(scan: makeBaseScan(), settings: settings, authToken: "test-token", userConsented: true)
        #expect(result.status == .refused)
        #expect(result.errorCode == .modelRefusal)
        #expect(result.predictedClass == .unknown)
    }

    // 6. Remote HTTP rejected as insecure transport
    do {
        let transport = MockHTTPTransport { _ in
            Issue.record("Insecure remote HTTP must be rejected before network I/O")
            throw URLError(.cancelled)
        }
        let insecureSettings = GatewaySettings(baseURLString: "http://remote.example.com")
        let result = await ExternalAIClient(transport: transport)
            .analyze(scan: makeBaseScan(), settings: insecureSettings, authToken: "test-token", userConsented: true)
        #expect(transport.callCount == 0)
        #expect(result.errorCode == .insecureTransport)
    }
}

@Test("AT-07: Retake resets previous scan results, ground truth, and external AI consent")
func testRetakeResetsResultsAndConsent() async throws {
    let url = URL(string: "https://gateway.example.internal/v1/analyze")!
    let okBody = #"{"status":"succeeded","predicted_class":"brass","rationale":"黄銅色です","observed_cues":["黄色光沢"],"model":"gpt-4.1-mini"}"#.data(using: .utf8)!
    let transport = MockHTTPTransport { _ in
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (okBody, resp)
    }
    let coordinator = ScanSessionCoordinator(aiClient: ExternalAIClient(transport: transport))

    let extractor = FeatureExtractor()
    let copper = try RGBAImageBuffer.solid(r: 185, g: 110, b: 78)
    let features = try extractor.extractFeatures(ambient: copper, flash: copper, magneticField: .notMeasured())

    var state = ScanSessionState()
    let firstScan = coordinator.completeCapture(
        state: &state,
        images: makeSampleImages(),
        captureConditions: makeDefaultConditions(),
        features: features
    )
    state.externalAIConsentGranted = true
    state = await coordinator.runExternalAI(
        state: state,
        settings: GatewaySettings(baseURLString: "https://gateway.example.internal"),
        authToken: "tok"
    )
    coordinator.setGroundTruth(state: &state, materialClass: .copper, note: "C1100")

    #expect(state.currentScan?.aiResult.status == .succeeded)
    #expect(state.currentScan?.comparison.status == .mismatched)
    #expect(state.currentScan?.groundTruth.materialClass == .copper)

    // Retake resets everything
    coordinator.resetForRetake(state: &state)
    #expect(state.currentScan == nil)
    #expect(state.externalAIConsentGranted == false)

    // New capture starts clean with a distinct scanId and consent = false
    let secondScan = coordinator.completeCapture(
        state: &state,
        images: makeSampleImages(),
        captureConditions: makeDefaultConditions(flashSupported: false),
        features: features
    )
    #expect(secondScan.scanId != firstScan.scanId)
    #expect(secondScan.aiResult.status == .notRequested)
    #expect(secondScan.groundTruth.status == .unconfirmed)
    #expect(state.externalAIConsentGranted == false)
}

// MARK: - AT-08 / AT-09 JSON Round-Trip & Null Preservation Tests

@Test("AT-08 / AT-09: JSON round-trip preserves images, null magnetic delta, predictions, and separated ground truth")
func testJSONExportRoundTripAndNullDistinction() throws {
    let extractor = FeatureExtractor()
    let brass = try RGBAImageBuffer.solid(r: 195, g: 170, b: 85)
    let features = try extractor.extractFeatures(
        ambient: brass,
        flash: brass,
        magneticField: .unavailable(reason: "磁気センサー非対応")
    )

    var state = ScanSessionState()
    let coordinator = ScanSessionCoordinator()
    let scanDate = Date(timeIntervalSince1970: 1_797_300_000)
    _ = coordinator.completeCapture(
        state: &state,
        images: makeSampleImages(),
        captureConditions: makeDefaultConditions(flashSupported: false),
        features: features,
        provenance: ProvenanceRecord(specimenId: "BR-001", surfaceCondition: "研磨"),
        scanId: "11111111-2222-3333-4444-555555555555",
        timestamp: scanDate
    )
    coordinator.setGroundTruth(state: &state, materialClass: .brass, note: "C2600", at: scanDate)

    let exporter = ScanRecordExporter()
    let jsonData = try coordinator.exportCurrentScanJSON(from: state)
    let jsonText = String(decoding: jsonData, as: UTF8.self)

    // Unknown magnetic delta MUST be explicitly serialized as JSON `null`, never `0` (Req 7)
    #expect(jsonText.contains("\"delta_micro_tesla\" : null"))
    #expect(!jsonText.contains("\"delta_micro_tesla\" : 0"))

    let decoded = try exporter.decode(from: jsonData)
    #expect(decoded.scanId == "11111111-2222-3333-4444-555555555555")
    #expect(decoded.schemaVersion == MetalScannerConstants.schemaVersion)
    #expect(decoded.features.magneticField.deltaMicroTesla == nil)
    #expect(decoded.features.magneticField.status == .sensorUnavailable)
    #expect(decoded.captureConditions.flashSupported == false)
    #expect(decoded.localResult.predictedClass == .brass)
    #expect(decoded.groundTruth.status == .confirmed)
    #expect(decoded.groundTruth.materialClass == .brass)
    #expect(decoded.images == makeSampleImages())
}
