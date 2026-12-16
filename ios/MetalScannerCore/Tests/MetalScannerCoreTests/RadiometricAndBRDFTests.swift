import Foundation
import Testing
@testable import MetalScannerCore

// MARK: - Phase 1: Bayer RAW Linearization & Linear Flash Subtraction Tests

@Test("Phase 1: Bayer 2x2 super-pixel linearizer accurately decodes all 4 CFA patterns and masks saturation")
func testBayerSuperPixelLinearization() throws {
    let linearizer = BayerLinearizer()
    for pattern in [BayerPattern.rggb, .bggr, .grbg, .gbrg] {
        let raw = try BayerRawBuffer.uniform(
            width: 16,
            height: 16,
            pattern: pattern,
            linearR: 0.60,
            linearG: 0.35,
            linearB: 0.15,
            blackLevel: 512.0,
            whiteLevel: 16383.0
        )
        let linearImg = try linearizer.superPixelLinearize(buffer: raw)
        #expect(linearImg.width == 8)
        #expect(linearImg.height == 8)
        let first = try #require(linearImg.pixels.first)
        #expect(!first.isSaturated)
        #expect(abs(first.r - 0.60) < 0.001)
        #expect(abs(first.g - 0.35) < 0.001)
        #expect(abs(first.b - 0.15) < 0.001)
    }

    // Saturation detection check
    let satRaw = try BayerRawBuffer.uniform(
        width: 8,
        height: 8,
        pattern: .rggb,
        linearR: 0.995,
        linearG: 0.50,
        linearB: 0.50
    )
    let satLinear = try linearizer.superPixelLinearize(buffer: satRaw)
    let allSaturated = satLinear.pixels.allSatisfy { $0.isSaturated }
    #expect(allSaturated)
}

@Test("Phase 1: Exposure-normalized linear flash subtraction isolates flash component under different shutter/ISO")
func testExposureNormalizedLinearFlashSubtraction() throws {
    let processor = RawRadiometricProcessor()

    // True ambient radiance: (0.20, 0.20, 0.20) per unit exposure
    // True flash-only radiance: (0.45, 0.25, 0.10) per unit exposure (copper-like)
    // Ambient shot at exposureScale = 1.0 (t=1/50, ISO=50)
    // Flash shot at exposureScale = 0.5 (t=1/100, ISO=50) to avoid highlight clipping
    let ambBuf = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.20, g: 0.20, b: 0.20)
    let flBuf = try LinearRGBImageBuffer.solid(
        width: 8,
        height: 8,
        r: (0.20 + 0.45) * 0.5,
        g: (0.20 + 0.25) * 0.5,
        b: (0.20 + 0.10) * 0.5
    )

    let ambMeta = RawExposureMetadata(
        exposureDurationSeconds: 0.02,
        iso: 50.0,
        illuminationMode: .ambientOnly,
        isBayerRAW: true
    )
    let flMeta = RawExposureMetadata(
        exposureDurationSeconds: 0.01,
        iso: 50.0,
        illuminationMode: .torchPulse,
        isBayerRAW: true
    )

    let ambStats = try processor.computeLinearStats(from: ambBuf)
    let flStats = try processor.computeLinearStats(from: flBuf)
    let delta = processor.computeLinearFlashDelta(
        ambientStats: ambStats,
        flashStats: flStats,
        ambientMeta: ambMeta,
        flashMeta: flMeta
    )

    #expect(delta.isExposureNormalized)
    #expect(abs(delta.deltaR - 0.45) < 1e-4)
    #expect(abs(delta.deltaG - 0.25) < 1e-4)
    #expect(abs(delta.deltaB - 0.10) < 1e-4)
    #expect(delta.flashContributionRatio > 1.0)
    #expect(delta.qualityWarning == nil)

    // Verify gray ramp linearity R^2 > 0.999
    let refY = [0.90, 0.59, 0.36, 0.19, 0.09, 0.03]
    let measY = refY.map { $0 * 0.85 }
    let r2 = processor.evaluateGrayLinearityR2(measuredLinearY: measY, referenceReflectanceY: refY)
    #expect(r2 > 0.9999)

    // High exposure ratio (e.g., True Tone flash overriding exposure lock by >4x) preserves ambient-equivalent scale and warns
    let ambHigh = RawExposureMetadata(exposureDurationSeconds: 0.03, iso: 640.0, illuminationMode: .ambientOnly)
    let flLow = RawExposureMetadata(exposureDurationSeconds: 0.01, iso: 50.0, illuminationMode: .trueToneFlash)
    let highRatioDelta = processor.computeLinearFlashDelta(
        ambientStats: ambStats,
        flashStats: flStats,
        ambientMeta: ambHigh,
        flashMeta: flLow
    )
    #expect(highRatioDelta.deltaLuminance > 1.0)
    #expect(highRatioDelta.qualityWarning?.contains("Torch") == true)
}

@Test("Phase 1: Low flash contribution ratio raises quality warning")
func testLowFlashContributionWarning() throws {
    let processor = RawRadiometricProcessor()
    let ambBuf = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.50, g: 0.50, b: 0.50)
    let flBuf = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.52, g: 0.52, b: 0.52)
    let ambStats = try processor.computeLinearStats(from: ambBuf)
    let flStats = try processor.computeLinearStats(from: flBuf)
    let delta = processor.computeLinearFlashDelta(ambientStats: ambStats, flashStats: flStats)

    #expect(delta.flashContributionRatio < 0.15)
    #expect(delta.qualityWarning != nil)
}

// MARK: - Phase 2: CIE L*a*b*, CIEDE2000 & Finlayson 2nd-Order RPCC Calibration Tests

@Test("Phase 2: CIEDE2000 matches Sharma-Wu-Dalal (2005) benchmark and XYZ<->Lab round-trip is exact")
func testColorimetryAndDeltaE2000() {
    let engine = ColorimetryEngine()

    // Published Sharma, Wu, Dalal (2005) Pair #1: expected ΔE_00 = 2.0425
    let lab1 = CIELab(l: 50.0, a: 2.6772, b: -79.7751)
    let lab2 = CIELab(l: 50.0, a: 0.0, b: -82.7485)
    let dE = engine.deltaE2000(lab1, lab2)
    #expect(abs(dE - 2.0425) < 0.001)

    // XYZ <-> Lab round-trip
    let sampleLab = CIELab(l: 63.2, a: 28.4, b: 22.1)
    let xyz = engine.labToXYZ(sampleLab, white: .d65White)
    let backLab = engine.xyzToLab(xyz, white: .d65White)
    #expect(abs(backLab.l - sampleLab.l) < 1e-6)
    #expect(abs(backLab.a - sampleLab.a) < 1e-6)
    #expect(abs(backLab.b - sampleLab.b) < 1e-6)
}

@Test("Phase 2: Finlayson degree-2 RPCC achieves low LOO ΔE00 and preserves exact exposure-scale invariance")
func testFinlaysonRPCCCalibrationAndScaleInvariance() throws {
    let engine = ColorimetryEngine()
    let calibrator = ColorCheckerCalibrator()

    // Simulate a realistic iPhone camera spectral distortion (cross-channel mixing + mild root-poly nonlinearity)
    let measuredPatches: [(r: Double, g: Double, b: Double)] = ColorCheckerReference.patches.map { patch in
        let lin = engine.xyzD65ToLinearSRGB(patch.xyzD65)
        let r0 = max(0.001, lin.r)
        let g0 = max(0.001, lin.g)
        let b0 = max(0.001, lin.b)
        // Simulated nonlinear camera spectral response (Luther-Ives mismatch under LED illuminant)
        let camR = 0.85 * r0 + 0.14 * g0 + 0.03 * b0 + 0.18 * sqrt(r0 * g0) - 0.06 * sqrt(r0 * b0)
        let camG = 0.06 * r0 + 0.88 * g0 + 0.05 * b0 + 0.14 * sqrt(g0 * b0) - 0.05 * sqrt(r0 * g0)
        let camB = 0.02 * r0 + 0.08 * g0 + 0.72 * b0 + 0.15 * sqrt(r0 * b0) - 0.04 * sqrt(g0 * b0)
        return (max(0.001, camR), max(0.001, camG), max(0.001, camB))
    }

    let profileRPCC = try calibrator.calibrate(
        measuredPatches: measuredPatches,
        modelType: .rootPolynomialDegree2,
        ridgeLambda: 1e-6,
        illuminationMode: .torchPulse,
        lightingEnvId: "lab_led_5000k"
    )
    let profileLinear = try calibrator.calibrate(
        measuredPatches: measuredPatches,
        modelType: .linear3x3,
        ridgeLambda: 1e-6,
        illuminationMode: .torchPulse,
        lightingEnvId: "lab_led_5000k"
    )

    // RPCC must meet practical target (LOO mean ΔE00 < 2.0) and outperform 3x3 linear CCM on nonlinear sensor response
    #expect(profileRPCC.looMeanDeltaE00 < 1.0)
    #expect(profileRPCC.looMeanDeltaE00 < profileLinear.looMeanDeltaE00)
    #expect(profileRPCC.grayLinearityR2 > 0.999)

    // Strict exposure-scale invariance: phi_2(k * c) = k * phi_2(c) => T(k * c) = k * T(c)
    let k = 2.35
    let xyzBase = profileRPCC.apply(linearR: 0.42, linearG: 0.27, linearB: 0.15)
    let xyzScaled = profileRPCC.apply(linearR: 0.42 * k, linearG: 0.27 * k, linearB: 0.15 * k)
    #expect(abs(xyzScaled.x - xyzBase.x * k) < 1e-9)
    #expect(abs(xyzScaled.y - xyzBase.y * k) < 1e-9)
    #expect(abs(xyzScaled.z - xyzBase.z * k) < 1e-9)
}

@Test("Phase 2: LocalRuleClassifier uses linear flash Lab to classify copper under tinted ambient and withholds silvery metals")
func testLocalRuleClassifierWithLinearLab() throws {
    let extractor = FeatureExtractor()
    let classifier = LocalRuleClassifier()

    // Heavy cool-blue ambient tint, but true copper flash response in linear space
    let ambLinear = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.05, g: 0.08, b: 0.15)
    let flLinear = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.65, g: 0.30, b: 0.23)

    let rawSet = try extractor.extractRawRadiometricFeatures(
        ambientLinear: ambLinear,
        flashLinear: flLinear
    )
    let dummySRGB = try RGBAImageBuffer.solid(r: 120, g: 120, b: 130)
    let features = try extractor.extractFeatures(
        ambient: dummySRGB,
        flash: dummySRGB,
        magneticField: .measured(baseline: 45.0, specimen: 45.5),
        rawRadiometric: rawSet
    )

    let copperResult = classifier.classify(features: features)
    #expect(copperResult.predictedClass == .copper)

    // True brass flash response in linear space -> classified as brass
    let ambBr = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.05, g: 0.08, b: 0.12)
    let flBr = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.65, g: 0.56, b: 0.22)
    let rawBr = try extractor.extractRawRadiometricFeatures(ambientLinear: ambBr, flashLinear: flBr)
    let brFeatures = try extractor.extractFeatures(
        ambient: dummySRGB,
        flash: dummySRGB,
        magneticField: .measured(baseline: 45.0, specimen: 45.3),
        rawRadiometric: rawBr
    )
    let brassResult = classifier.classify(features: brFeatures)
    #expect(brassResult.predictedClass == .brass)

    // Silvery metal (Titanium-like darker neutral Lab) MUST still be withheld as unknown (FR-06)
    let ambTi = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.10, g: 0.10, b: 0.10)
    let flTi = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.36, g: 0.35, b: 0.33)
    let rawTi = try extractor.extractRawRadiometricFeatures(ambientLinear: ambTi, flashLinear: flTi)
    let tiFeatures = try extractor.extractFeatures(
        ambient: dummySRGB,
        flash: dummySRGB,
        magneticField: .measured(baseline: 45.0, specimen: 46.0),
        rawRadiometric: rawTi
    )
    let tiResult = classifier.classify(features: tiFeatures)
    #expect(tiResult.predictedClass == .unknown)
    #expect(tiResult.candidateClasses.contains(.titanium))
}

// MARK: - Phase 3: Multi-Angle BRDF, Anisotropy & Extended Feature Vector Tests

@Test("Phase 3: Multi-angle BRDF separates specular decay slope, dichromatic chroma shift, and hairline anisotropy")
func testMultiAngleBRDFAndAnisotropy() throws {
    let analyzer = MultiAngleBRDFAnalyzer()

    // 1. Tilt angle helper
    #expect(abs(analyzer.tiltAngleFromHorizontalPlane(gx: 0.0, gy: 0.0, gz: -1.0) - 0.0) < 1e-4)
    #expect(abs(analyzer.tiltAngleFromHorizontalPlane(gx: 0.0, gy: 0.5, gz: -sqrt(0.75)) - 30.0) < 0.01)
    #expect(analyzer.isWithinAngleTolerance(measuredTiltDeg: 28.5, targetAngleDeg: 30.0, toleranceDeg: 3.0))

    // 2. Structure tensor anisotropy: horizontal brushed hairline stripes vs isotropic checkerboard
    var brushedPixels: [LinearRGBPixel] = []
    for y in 0..<16 {
        let v = 0.5 + 0.35 * sin(Double(y) * 1.1)
        for _ in 0..<16 {
            brushedPixels.append(LinearRGBPixel(r: v, g: v, b: v))
        }
    }
    let brushedBuf = try LinearRGBImageBuffer(width: 16, height: 16, pixels: brushedPixels)
    let anisoBrushed = analyzer.computeStructureTensorAnisotropy(from: brushedBuf)
    #expect(anisoBrushed > 0.85)

    var checkerPixels: [LinearRGBPixel] = []
    for y in 0..<16 {
        for x in 0..<16 {
            let v = ((x + y) % 2 == 0) ? 0.8 : 0.2
            checkerPixels.append(LinearRGBPixel(r: v, g: v, b: v))
        }
    }
    let checkerBuf = try LinearRGBImageBuffer(width: 16, height: 16, pixels: checkerPixels)
    let anisoChecker = analyzer.computeStructureTensorAnisotropy(from: checkerBuf)
    #expect(anisoChecker < 0.15)

    // 3. Smooth specular surface (rapid flash intensity falloff from 15° to 45°) vs rough matte surface
    func makeObs(angle: Double, deltaY: Double, a: Double, b: Double, aniso: Double) -> AngleObservation {
        let delta = LinearFlashDelta(
            deltaR: deltaY, deltaG: deltaY, deltaB: deltaY,
            deltaLuminance: deltaY, flashContributionRatio: 1.5, isExposureNormalized: true
        )
        let lab = RobustLabStats(
            medianL: 65, medianA: a, medianB: b,
            medianChroma: sqrt(a * a + b * b), hueAngleDegrees: 45,
            trimmedMeanL: 65, trimmedMeanA: a, trimmedMeanB: b,
            p10L: 60, p90L: 70, iqrL: 4, iqrA: 1, iqrB: 1,
            clippedRatio: 0.01, validPixelCount: 100
        )
        return AngleObservation(
            targetAngleDeg: angle,
            measuredTiltDeg: angle,
            linearFlashDelta: delta,
            ambientLab: lab,
            flashOnlyLab: lab,
            structureTensorAnisotropy: aniso
        )
    }

    let smoothSummary = analyzer.summarize(observations: [
        makeObs(angle: 15, deltaY: 0.80, a: 2.0, b: 2.0, aniso: anisoBrushed),
        makeObs(angle: 30, deltaY: 0.25, a: 2.5, b: 2.5, aniso: anisoBrushed),
        makeObs(angle: 45, deltaY: 0.06, a: 3.0, b: 3.0, aniso: anisoBrushed)
    ])
    let roughSummary = analyzer.summarize(observations: [
        makeObs(angle: 15, deltaY: 0.30, a: 1.0, b: 1.0, aniso: anisoChecker),
        makeObs(angle: 30, deltaY: 0.27, a: 10.0, b: 12.0, aniso: anisoChecker),
        makeObs(angle: 45, deltaY: 0.24, a: 18.0, b: 20.0, aniso: anisoChecker)
    ])

    #expect(smoothSummary.specularDecaySlope > roughSummary.specularDecaySlope * 4.0)
    #expect(roughSummary.chromaShiftAcrossAngles > 20.0)
    #expect(smoothSummary.meanAnisotropyIndex > 0.85)
}

@Test("Phase 3: MultimodalFeatureVectorBuilder v2 outputs 1568-dim vector and ScanRecord JSON round-trips RAW/BRDF")
func testExtendedFeatureVectorAndJSONRoundTrip() throws {
    let extractor = FeatureExtractor()
    let ambSRGB = try RGBAImageBuffer.solid(r: 180, g: 130, b: 90)
    let flSRGB = try RGBAImageBuffer.solid(r: 200, g: 145, b: 100)
    let ambLin = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.2, g: 0.15, b: 0.10)
    let flLin = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.55, g: 0.30, b: 0.15)
    let rawFeat = try extractor.extractRawRadiometricFeatures(ambientLinear: ambLin, flashLinear: flLin)

    let features = try extractor.extractFeatures(
        ambient: ambSRGB,
        flash: flSRGB,
        magneticField: .measured(baseline: 45.0, specimen: 45.5),
        rawRadiometric: rawFeat
    )

    let builder = MultimodalFeatureVectorBuilder()
    let emb = Array(repeating: Float(0.1), count: 768)
    let vecV1 = try builder.build(ambientVisionEmbedding: emb, flashVisionEmbedding: emb, features: features)
    let vecV2 = try builder.buildV2(ambientVisionEmbedding: emb, flashVisionEmbedding: emb, features: features)
    #expect(vecV1.count == 1552)
    #expect(vecV2.count == 1568)
    #expect(vecV2[1552] == 1.0) // hasRaw flag

    // Round-trip ScanRecord with new optional RAW/provenance fields
    let record = ScanRecord(
        schemaVersion: MetalScannerConstants.schemaVersionV2,
        images: ScanImages(
            ambientROIImageBase64: Data([0xFF, 0xD8, 0xFF]).base64EncodedString(),
            flashROIImageBase64: Data([0xFF, 0xD8, 0xFF]).base64EncodedString(),
            width: 8,
            height: 8
        ),
        captureConditions: CaptureConditions(
            exposureLock: .locked,
            whiteBalanceLock: .locked,
            focusLock: .locked,
            flashSupported: true,
            flashFired: true,
            illuminationMode: .torchPulse,
            capturedBayerRAW: true,
            ambientExposure: RawExposureMetadata(exposureDurationSeconds: 0.02, iso: 50, illuminationMode: .ambientOnly),
            flashExposure: RawExposureMetadata(exposureDurationSeconds: 0.01, iso: 50, illuminationMode: .torchPulse)
        ),
        features: features,
        localResult: LocalRuleClassifier().classify(features: features),
        provenance: ProvenanceRecord(
            specimenId: "SP-CU-001",
            lightingEnvId: "factory_led_A",
            calibrationId: "cal-001",
            alloyGrade: "C1100"
        )
    )

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let data = try encoder.encode(record)
    let decoded = try decoder.decode(ScanRecord.self, from: data)
    #expect(decoded.captureConditions.capturedBayerRAW == true)
    #expect(decoded.captureConditions.illuminationMode == .torchPulse)
    #expect(decoded.features.rawRadiometric?.linearFlashDelta.deltaLuminance == rawFeat.linearFlashDelta.deltaLuminance)
    #expect(decoded.provenance?.lightingEnvId == "factory_led_A")
    #expect(decoded.provenance?.alloyGrade == "C1100")
}

@Test("A-1: MultimodalFeatureVectorBuilder migrates legacy 1552-dim v1 vectors to 1568-dim v2 preserving Vision prefix")
func testMigrateV1VectorToV2() throws {
    let extractor = FeatureExtractor()
    let srgb = try RGBAImageBuffer.solid(r: 180, g: 130, b: 90)
    let ambLin = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.2, g: 0.15, b: 0.10)
    let flLin = try LinearRGBImageBuffer.solid(width: 8, height: 8, r: 0.55, g: 0.30, b: 0.15)
    let rawFeat = try extractor.extractRawRadiometricFeatures(ambientLinear: ambLin, flashLinear: flLin)
    let features = try extractor.extractFeatures(
        ambient: srgb,
        flash: srgb,
        magneticField: .measured(baseline: 45.0, specimen: 60.0),
        rawRadiometric: rawFeat
    )

    let builder = MultimodalFeatureVectorBuilder()
    let ambEmb = (0..<768).map { Float($0 % 7) * 0.1 }
    let flEmb = (0..<768).map { Float(($0 + 3) % 7) * 0.1 }
    let v1 = try builder.build(ambientVisionEmbedding: ambEmb, flashVisionEmbedding: flEmb, features: features)
    let v2Direct = try builder.buildV2(ambientVisionEmbedding: ambEmb, flashVisionEmbedding: flEmb, features: features)
    let v2Migrated = try builder.migrateToV2(vector: v1, features: features)

    #expect(v1.count == 1552)
    #expect(v2Migrated.count == 1568)
    #expect(v2Migrated == v2Direct)
    // Idempotent when already 1568-dim
    #expect(try builder.migrateToV2(vector: v2Direct, features: features) == v2Direct)
}

@Test("A-2: DNGDirectBayerParser round-trips uncompressed 16-bit Bayer DNG across all CFA patterns")
func testDNGDirectBayerParserRoundTrip() throws {
    let parser = DNGDirectBayerParser()
    let linearizer = BayerLinearizer()

    for pattern in [BayerPattern.rggb, .bggr, .grbg, .gbrg] {
        let original = try BayerRawBuffer.uniform(
            width: 16,
            height: 12,
            pattern: pattern,
            linearR: 0.55,
            linearG: 0.32,
            linearB: 0.14,
            blackLevel: 512.0,
            whiteLevel: 16383.0
        )
        let dngData = parser.encodeUncompressedBayerDNG(buffer: original)
        let parsed = try parser.parseBayerBuffer(from: dngData)

        #expect(parsed.width == 16)
        #expect(parsed.height == 12)
        #expect(parsed.pattern == pattern)
        #expect(parsed.samples == original.samples)
        #expect(parsed.blackLevel == original.blackLevel)
        #expect(parsed.whiteLevel == original.whiteLevel)

        let lin = try linearizer.superPixelLinearize(buffer: parsed)
        let first = try #require(lin.pixels.first)
        #expect(abs(first.r - 0.55) < 0.001)
        #expect(abs(first.g - 0.32) < 0.001)
        #expect(abs(first.b - 0.14) < 0.001)
    }
}

@Test("PR #10: Adaptive Torch saturation guard and zoom-aware DNG sensor ROI mapping")
func testAdaptiveTorchAndSensorROIMapping() {
    let processor = RawRadiometricProcessor()

    // Heavy close-range clipping steps down aggressively to 0.04
    let stepDownHeavy = processor.recommendedRetryTorchLevel(
        currentLevel: 0.20,
        flashClippedRatio: 0.96,
        flashContributionRatio: -1.0
    )
    #expect(stepDownHeavy == 0.04)

    // Moderate clipping steps down moderately
    let stepDownMid = processor.recommendedRetryTorchLevel(
        currentLevel: 0.20,
        flashClippedRatio: 0.30,
        flashContributionRatio: 2.0
    )
    #expect(stepDownMid != nil && stepDownMid! < 0.10)

    // Low flash contribution with no clipping boosts Torch level
    let boost = processor.recommendedRetryTorchLevel(
        currentLevel: 0.20,
        flashClippedRatio: 0.0,
        flashContributionRatio: 0.08
    )
    #expect(boost != nil && boost! >= 0.60)

    // Healthy linear sweet spot needs no retry
    let sweetSpot = processor.recommendedRetryTorchLevel(
        currentLevel: 0.20,
        flashClippedRatio: 0.02,
        flashContributionRatio: 2.5
    )
    #expect(sweetSpot == nil)

    // Zoom-aware DNG sensor ROI mapping preserves center and shrinks width/height by 1/zoom
    let mappedDefault2x = ROIRectNormalized.defaultCenter.scaledForUncroppedSensor(zoomFactor: 2.0)
    #expect(abs(mappedDefault2x.width - 0.175) < 1e-6)
    #expect(abs(mappedDefault2x.height - 0.175) < 1e-6)
    #expect(abs((mappedDefault2x.x + mappedDefault2x.width * 0.5) - 0.5) < 1e-6)
    #expect(abs((mappedDefault2x.y + mappedDefault2x.height * 0.5) - 0.5) < 1e-6)

    let mappedSmall2x = ROIRectNormalized.smallCenter.scaledForUncroppedSensor(zoomFactor: 2.0)
    #expect(abs(mappedSmall2x.width - 0.09) < 1e-6)
    #expect(abs(mappedSmall2x.height - 0.09) < 1e-6)
    #expect(ROIRectNormalized.smallCenter.scaledForUncroppedSensor(zoomFactor: 1.0) == .smallCenter)
}

@Test("Exp 2: Single-point white-reference calibration neutralizes tinted Torch LED and preserves scale invariance")
func testWhiteReference1PointCalibration() throws {
    let calibrator = ColorCheckerCalibrator()
    // Simulated warm/magenta-biased Torch LED reflection off neutral white paper
    let profile = try calibrator.calibrateFromWhiteReference(
        deltaR: 0.28,
        deltaG: 0.22,
        deltaB: 0.14,
        illuminationMode: .torchPulse,
        lightingEnvId: "fluorescent_1"
    )
    #expect(profile.modelType == .whiteReference1Point)
    #expect(profile.trainMeanDeltaE00 < 0.01)

    // Neutral reflector at any scale (0.5x, 1.0x, 2.0x) maps to exact a*=0, b*=0
    for scale in [0.5, 1.0, 2.0] {
        let lab = profile.applyToLab(
            linearR: 0.28 * scale,
            linearG: 0.22 * scale,
            linearB: 0.14 * scale
        )
        #expect(abs(lab.a) < 0.05)
        #expect(abs(lab.b) < 0.05)
        #expect(lab.chroma < 0.05)
    }

    // Copper reflector (R=0.80, G=0.45, B=0.25) under same biased Torch LED recovers exact ideal D65 copper Lab
    let cuLab = profile.applyToLab(
        linearR: 0.28 * 0.80,
        linearG: 0.22 * 0.45,
        linearB: 0.14 * 0.25
    )
    let yRef = 0.2126 * 0.28 + 0.7152 * 0.22 + 0.0722 * 0.14
    let idealCuLab = ColorimetryEngine().computeLabFromLinearTriplet(
        r: yRef * 0.80,
        g: yRef * 0.45,
        b: yRef * 0.25
    )
    #expect(ColorimetryEngine().deltaE2000(cuLab, idealCuLab) < 0.05)
    #expect(cuLab.a > 8.0)
    #expect(cuLab.b > 10.0)
    #expect(cuLab.hueAngleDegrees >= 25.0 && cuLab.hueAngleDegrees <= 65.0)
}
