import Foundation
import Testing
@testable import MetalScannerCore

// MARK: - AT-02 / AT-06 / COM-01..COM-05 Mode Switching, Unsaved Confirmation, Consent Reset, Material Handoff

@Test("AT-02 / AT-06: Mode router handles availability, unsaved discard confirmation, and resets external AI consent")
func testModeRouterStateTransitionsAndConsentReset() throws {
    let router = AppModeRouter()
    var availability = AppModeState.defaultAvailability
    availability[.reuse] = .unavailable(reason: "P2 準備中")

    var modeState = AppModeState(
        activeMode: .identify,
        hasUnsavedIdentifyChanges: true,
        modeAvailability: availability
    )
    var identifySession = ScanSessionState(externalAIConsentGranted: true)

    // 1. Switching to an unavailable mode is blocked cleanly (COM-01, AT-02)
    let unavailableOutcome = router.requestSwitch(
        to: .reuse,
        modeState: &modeState,
        identifySession: &identifySession
    )
    #expect(unavailableOutcome == .blockedUnavailable(mode: .reuse, reason: "P2 準備中"))
    #expect(modeState.activeMode == .identify)

    // 2. Switching away with unsaved changes requires explicit discard confirmation (COM-04, AT-02)
    let pendingOutcome = router.requestSwitch(
        to: .measure,
        modeState: &modeState,
        identifySession: &identifySession
    )
    #expect(pendingOutcome == .requiresDiscardConfirmation(pendingMode: .measure))
    #expect(modeState.pendingModeSwitch == .measure)
    #expect(modeState.activeMode == .identify)

    // Cancel keeps current mode intact
    router.cancelPendingSwitch(modeState: &modeState)
    #expect(modeState.pendingModeSwitch == nil)
    #expect(modeState.activeMode == .identify)

    // Request again and confirm discard -> switches mode AND resets external AI consent (AT-06)
    _ = router.requestSwitch(to: .measure, modeState: &modeState, identifySession: &identifySession)
    let confirmedOutcome = router.confirmDiscardAndSwitch(modeState: &modeState, identifySession: &identifySession)
    #expect(confirmedOutcome == .switched(to: .measure, resetExternalConsent: false))
    #expect(modeState.activeMode == .measure)
    #expect(modeState.hasUnsavedIdentifyChanges == false)
    #expect(identifySession.externalAIConsentGranted == false)

    // 3. Switching back without unsaved changes also resets consent if it was set
    identifySession.externalAIConsentGranted = true
    let cleanSwitch = router.requestSwitch(to: .identify, modeState: &modeState, identifySession: &identifySession)
    #expect(cleanSwitch == .switched(to: .identify, resetExternalConsent: true))
    #expect(identifySession.externalAIConsentGranted == false)
}

@Test("COM-05: Material handoff requires explicit confirmation and preserves source scan ID")
func testMaterialHandoffRequiresConfirmation() throws {
    let extractor = FeatureExtractor()
    let img = try RGBAImageBuffer.solid(r: 185, g: 110, b: 78)
    let features = try extractor.extractFeatures(ambient: img, flash: img, magneticField: .notMeasured())
    let local = LocalRuleClassifier().classify(features: features)
    let dummyB64 = Data([0xFF, 0xD8, 0xFF, 0xE0]).base64EncodedString()
    var scan = ScanRecord(
        scanId: "scan-source-1234",
        images: ScanImages(ambientROIImageBase64: dummyB64, flashROIImageBase64: dummyB64, width: 16, height: 16),
        captureConditions: CaptureConditions(exposureLock: .locked, whiteBalanceLock: .locked, focusLock: .locked, flashSupported: true, flashFired: true),
        features: features,
        localResult: local
    )

    // Unconfirmed scan without explicit confirmed class throws
    #expect(throws: MaterialHandoffError.unconfirmedMaterial) {
        _ = try MaterialHandoffPayload.fromConfirmedIdentifyScan(scan)
    }

    // Unknown class cannot be handed off as confirmed
    #expect(throws: MaterialHandoffError.unknownMaterialNotAllowed) {
        _ = try MaterialHandoffPayload.fromConfirmedIdentifyScan(scan, confirmedClass: .unknown)
    }

    // Confirmed ground truth succeeds and preserves source scan ID & density
    scan.groundTruth = .confirmed(.carbonSteel, note: "SS400 ミルシート確認")
    let payload = try MaterialHandoffPayload.fromConfirmedIdentifyScan(scan, grade: "SS400")
    #expect(payload.sourceScanId == "scan-source-1234")
    #expect(payload.materialClass == .carbonSteel)
    #expect(payload.densityKgPerM3 == 7850.0)
    #expect(payload.confirmationStatus == .confirmed)

    let router = AppModeRouter()
    var modeState = AppModeState(activeMode: .identify)
    var session = ScanSessionState(externalAIConsentGranted: true)
    let outcome = router.handoffConfirmedMaterial(payload, modeState: &modeState, identifySession: &session)
    #expect(outcome == .switched(to: .measure, resetExternalConsent: true))
    #expect(modeState.handedOffMaterial?.sourceScanId == "scan-source-1234")
    #expect(session.externalAIConsentGranted == false)
}

// MARK: - AT-12 / AT-13 / AT-16 SI-Unit Quantity Calculations

@Test("AT-13: Steel plate calculation example produces 160.925 kg (display 160.9 kg) and 68.3% remaining ratio")
func testSteelPlateSpecificationExample() throws {
    let calc = QuantityCalculator()
    let result = try calc.calculateSteelPlateFromArea(
        areaM2: 2.05,
        thicknessMM: 10.0,
        densityKgPerM3: 7850.0,
        originalAreaM2: 3.0,
        isCalibrated: true
    )

    #expect(result.status == .estimated)
    #expect(result.estimatedWeightKg != nil)
    #expect(abs((result.estimatedWeightKg ?? 0) - 160.925) < 1e-6)
    #expect(QuantityCalculator.formatWeightKg(result.estimatedWeightKg!) == "160.9 kg")

    #expect(result.remainingRatioPercent != nil)
    #expect(abs((result.remainingRatioPercent ?? 0) - 68.3333333) < 1e-4)
    #expect(QuantityCalculator.formatRemainingRatioPercent(result.remainingRatioPercent!) == "68.3%")
}

@Test("AT-12: Missing scale, thickness, or density prevents confirmed weight output")
func testMissingInputsPreventConfirmedWeight() throws {
    let calc = QuantityCalculator()
    let plate = Polygon2D.rectangle(width: 2000, height: 1000) // 2.0 m²

    // 1. Uncalibrated -> unmeasurable, nil weight
    let uncalibrated = try calc.calculateSteelPlate(
        outerContourMM: plate,
        holesMM: [],
        thicknessMM: 10.0,
        densityKgPerM3: 7850.0,
        isCalibrated: false
    )
    #expect(uncalibrated.status == .unmeasurable)
    #expect(uncalibrated.estimatedWeightKg == nil)

    // 2. Missing thickness -> unconfirmed, nil weight
    let noThickness = try calc.calculateSteelPlate(
        outerContourMM: plate,
        holesMM: [],
        thicknessMM: nil,
        densityKgPerM3: 7850.0,
        isCalibrated: true
    )
    #expect(noThickness.status == .unconfirmed)
    #expect(noThickness.estimatedWeightKg == nil)
    #expect(abs(noThickness.netAreaM2 - 2.0) < 1e-6)

    // 3. Missing density -> unconfirmed, nil weight, nil remaining ratio when original area absent
    let noDensity = try calc.calculateSteelPlate(
        outerContourMM: plate,
        holesMM: [],
        thicknessMM: 10.0,
        densityKgPerM3: nil,
        originalAreaM2: nil,
        isCalibrated: true
    )
    #expect(noDensity.status == .unconfirmed)
    #expect(noDensity.estimatedWeightKg == nil)
    #expect(noDensity.remainingRatioPercent == nil)
}

@Test("QTY-05: Steel plate with internal holes subtracts hole areas accurately")
func testSteelPlateContourWithHoles() throws {
    let calc = QuantityCalculator()
    // 2000 x 1500 mm = 3.00 m² outer, minus two holes: 500x1000 (0.50 m²) and 900x500 (0.45 m²) => 2.05 m²
    let outer = Polygon2D.rectangle(x: 0, y: 0, width: 2000, height: 1500)
    let hole1 = Polygon2D.rectangle(x: 100, y: 100, width: 500, height: 1000)
    let hole2 = Polygon2D.rectangle(x: 800, y: 200, width: 900, height: 500)

    let res = try calc.calculateSteelPlate(
        outerContourMM: outer,
        holesMM: [hole1, hole2],
        thicknessMM: 10.0,
        densityKgPerM3: 7850.0,
        originalAreaM2: 3.0,
        isCalibrated: true
    )
    #expect(abs(res.outerAreaM2 - 3.0) < 1e-6)
    #expect(abs(res.holesAreaM2 - 0.95) < 1e-6)
    #expect(abs(res.netAreaM2 - 2.05) < 1e-6)
    #expect(abs((res.estimatedWeightKg ?? 0) - 160.925) < 1e-6)
}

@Test("AT-16: Section steel, round bar, pipe, coil, and scrap calculators validate inputs and compute SI formulas")
func testAllShapeCalculatorsAndValidation() throws {
    let calc = QuantityCalculator()

    // 1. Section steel: 3 x 6.0m of H-200x200 (49.9 kg/m) => 18.0 m, 898.2 kg
    let hBeam = try calc.calculateSectionSteel(lengthM: 6.0, count: 3, unitWeightKgPerM: 49.9)
    #expect(hBeam.count == 3)
    #expect(abs(hBeam.totalLengthM - 18.0) < 1e-6)
    #expect(abs((hBeam.estimatedWeightKg ?? 0) - 898.2) < 1e-6)

    // 2. Round bar: D=100mm (0.1m), L=2m, count=2, rho=7850
    let roundBar = try calc.calculateRoundBar(diameterMM: 100, lengthsM: [2.0, 2.0], densityKgPerM3: 7850)
    let expectedRoundVol = (.pi * 0.1 * 0.1 / 4.0) * 4.0
    #expect(abs(roundBar.volumeM3 - expectedRoundVol) < 1e-9)
    #expect(abs((roundBar.estimatedWeightKg ?? 0) - expectedRoundVol * 7850.0) < 1e-6)

    // 3. Pipe with wall thickness: D=100mm, t=5mm => d=90mm
    let pipe = try calc.calculatePipe(outerDiameterMM: 100, wallThicknessMM: 5, lengthsM: [3.0], densityKgPerM3: 7850)
    #expect(abs(pipe.resolvedInnerDiameterMM - 90.0) < 1e-6)
    let expectedPipeVol = (.pi * (0.1 * 0.1 - 0.09 * 0.09) / 4.0) * 3.0
    #expect(abs(pipe.volumeM3 - expectedPipeVol) < 1e-9)

    // Pipe invalid: inner >= outer rejected
    #expect(throws: QuantityCalculationError.innerDiameterNotLessThanOuter) {
        _ = try calc.calculatePipe(outerDiameterMM: 100, innerDiameterMM: 100, lengthsM: [1.0], densityKgPerM3: 7850)
    }
    #expect(throws: QuantityCalculationError.innerDiameterNotLessThanOuter) {
        _ = try calc.calculatePipe(outerDiameterMM: 100, wallThicknessMM: 50, lengthsM: [1.0], densityKgPerM3: 7850)
    }

    // 4. Coil: D_outer=1200mm, D_core=508mm, width=1000mm, t=2.0mm, f=0.95, rho=7850
    let coil = try calc.calculateMetalCoil(
        outerDiameterMM: 1200,
        coreDiameterMM: 508,
        widthMM: 1000,
        thicknessMM: 2.0,
        fillFactor: 0.95,
        densityKgPerM3: 7850
    )
    let expectedCoilVol = (.pi * (1.2 * 1.2 - 0.508 * 0.508) / 4.0) * 1.0 * 0.95
    #expect(abs(coil.volumeM3 - expectedCoilVol) < 1e-9)
    #expect(abs((coil.estimatedWeightKg ?? 0) - expectedCoilVol * 7850.0) < 1e-5)
    #expect(abs((coil.unrolledLengthM ?? 0) - (expectedCoilVol / (1.0 * 0.002))) < 1e-5)

    // Coil invalid fill factor and core >= outer rejected
    #expect(throws: QuantityCalculationError.invalidFillFactor) {
        _ = try calc.calculateMetalCoil(outerDiameterMM: 1200, coreDiameterMM: 508, widthMM: 1000, thicknessMM: 2, fillFactor: 1.2, densityKgPerM3: 7850)
    }
    #expect(throws: QuantityCalculationError.coreDiameterNotLessThanOuter) {
        _ = try calc.calculateMetalCoil(outerDiameterMM: 500, coreDiameterMM: 508, widthMM: 1000, thicknessMM: 2, fillFactor: 0.95, densityKgPerM3: 7850)
    }

    // 5. Scrap range
    let scrap = try calc.calculateMetalScrap(bulkVolumeM3: 2.5, bulkDensityMinKgPerM3: 1000, bulkDensityMaxKgPerM3: 1800)
    #expect(abs(scrap.weightRangeMinKg - 2500.0) < 1e-6)
    #expect(abs(scrap.weightRangeMaxKg - 4500.0) < 1e-6)
}

// MARK: - QTY-02 / QTY-03 / QTY-04 Homography, Segmentation & Capture Quality Tests

@Test("QTY-02: Planar homography rectifies perspective-distorted plate coordinates to millimeter accuracy")
func testPlanarHomographyRectification() throws {
    // True world plane coordinates -> projected via known projective transform to image plane
    func project(_ p: Point2D) -> Point2D {
        // Synthetic projective camera view of Z=0 plane
        let w = 0.0002 * p.x + 0.0003 * p.y + 1.0
        let u = (0.5 * p.x + 0.05 * p.y + 100.0) / w
        let v = (-0.04 * p.x + 0.48 * p.y + 80.0) / w
        return Point2D(x: u, y: v)
    }

    // 100mm x 100mm reference marker at (0,0)-(100,100)
    let markerWorld = [
        Point2D(x: 0, y: 0),
        Point2D(x: 100, y: 0),
        Point2D(x: 100, y: 100),
        Point2D(x: 0, y: 100)
    ]
    let markerImage = markerWorld.map(project)
    let homography = try PlanarHomography.fromReferenceRectangle(imageCorners: markerImage, widthMM: 100, heightMM: 100)
    #expect(homography.meanReprojectionErrorMM < 1e-4)

    // Test a 500mm x 300mm steel plate elsewhere on the SAME plane
    let plateWorld = Polygon2D.rectangle(x: 150, y: 50, width: 500, height: 300)
    let plateImage = Polygon2D(points: plateWorld.points.map(project))
    let rectified = try #require(homography.transform(plateImage))

    // Recovered area should match 500 * 300 = 150,000 mm² to within 0.01%
    let relErr = abs(rectified.area() - 150_000.0) / 150_000.0
    #expect(relErr < 1e-4)
}

@Test("QTY-03 / QTY-04: Synthetic plate with hole and reference marker segments accurately and checks capture quality")
func testPlateSegmentationAndCaptureQuality() throws {
    let w = 120, h = 120
    // White background (235, 235, 235)
    var bytes = [UInt8](repeating: 235, count: w * h * 4)
    func setPixel(_ x: Int, _ y: Int, r: UInt8, g: UInt8, b: UInt8) {
        let idx = (y * w + x) * 4
        bytes[idx] = r; bytes[idx + 1] = g; bytes[idx + 2] = b; bytes[idx + 3] = 255
    }
    for y in 0..<h { for x in 0..<w { setPixel(x, y, r: 235, g: 235, b: 235) } }

    // Draw steel plate (dark gray 70,75,80) from x: 35..105, y: 20..100
    for y in 20..<100 {
        for x in 35..<105 {
            setPixel(x, y, r: 70, g: 75, b: 80)
        }
    }
    // Punch an internal hole (background color) from x: 55..80, y: 45..70
    for y in 45..<70 {
        for x in 55..<80 {
            setPixel(x, y, r: 235, g: 235, b: 235)
        }
    }
    // Draw a dark-bordered square reference marker at x: 8..24, y: 8..24 with bright inner patch
    for y in 8..<24 {
        for x in 8..<24 {
            let isInner = (x >= 12 && x < 20 && y >= 12 && y < 20)
            if isInner {
                setPixel(x, y, r: 240, g: 240, b: 240)
            } else {
                setPixel(x, y, r: 15, g: 15, b: 15)
            }
        }
    }

    let buffer = try RGBAImageBuffer(width: w, height: h, bytes: bytes)
    let segmenter = PlateContourSegmenter()
    let seg = segmenter.segmentPlate(from: buffer)

    #expect(seg.markerCornersNormalized != nil)
    #expect(seg.outerContourNormalized != nil)
    #expect(seg.holesNormalized.count == 1)
    #expect(seg.touchesImageBorder == false)

    let quality = CaptureQualityAnalyzer().analyze(
        buffer: buffer,
        touchesImageBorder: seg.touchesImageBorder,
        markerDetected: seg.markerCornersNormalized != nil
    )
    #expect(quality.markerDetected == true)
    #expect(quality.retakeRecommended == false)

    // Blurry uniform image triggers retake warning
    let uniform = try RGBAImageBuffer.solid(width: 32, height: 32, r: 254, g: 254, b: 254)
    let badQuality = CaptureQualityAnalyzer().analyze(
        buffer: uniform,
        touchesImageBorder: true,
        markerDetected: false
    )
    #expect(badQuality.retakeRecommended == true)
    #expect(badQuality.warnings.contains(where: { $0.code == .blurry }))
    #expect(badQuality.warnings.contains(where: { $0.code == .overexposed }))
    #expect(badQuality.warnings.contains(where: { $0.code == .markerMissing }))
}

// MARK: - AT-17 CAD SVG/DXF Export & Round-Trip Import + Security Validation

@Test("AT-17 / NFR-07: SVG and DXF export preserve mm coordinates, outer contour, holes, and reject unsafe scripts")
func testCADExportImportRoundTripAndSecurity() throws {
    let outer = Polygon2D.rectangle(x: 10, y: 20, width: 1000, height: 600)
    let hole = Polygon2D.rectangle(x: 210, y: 170, width: 200, height: 150)
    let geo = ContourGeometryMM(outerContour: outer.points, holes: [hole.points])

    let exporter = ContourCADExporter()
    let importer = CADContourImporter()

    // SVG round-trip
    let svg = try exporter.exportSVG(geometry: geo, measurementId: "meas-001")
    #expect(svg.contains("width=\"1000.000mm\""))
    #expect(svg.contains("height=\"600.000mm\""))
    let importedSVG = try importer.importSVG(svg, name: "remnant.svg")
    #expect(abs(importedSVG.outerContourMM.area() - 600_000.0) < 1.0)
    #expect(importedSVG.holesMM.count == 1)
    #expect(abs(importedSVG.holesMM[0].area() - 30_000.0) < 1.0)

    // DXF round-trip ($INSUNITS = 4 mm, OUTER_CONTOUR + HOLES)
    let dxf = try exporter.exportDXF(geometry: geo, measurementId: "meas-001")
    #expect(dxf.contains("$INSUNITS\n70\n4"))
    #expect(dxf.contains("OUTER_CONTOUR"))
    #expect(dxf.contains("HOLES"))
    let importedDXF = try importer.importDXF(dxf, name: "remnant.dxf")
    #expect(abs(importedDXF.outerContourMM.area() - 600_000.0) < 1.0)
    #expect(importedDXF.holesMM.count == 1)
    #expect(abs(importedDXF.holesMM[0].area() - 30_000.0) < 1.0)

    // Unsafe SVG rejected (NFR-07)
    let maliciousSVG = "<svg><script>alert(1)</script><rect width='100' height='100'/></svg>"
    #expect(throws: CADIOError.unsafeContentDetected) {
        _ = try importer.importSVG(maliciousSVG)
    }
}

// MARK: - AT-18 Reuse Assessment & 2D Nesting Constraints

@Test("AT-18: Reuse nesting respects outer bounds, holes, kerf, margins, rotations, and material compatibility")
func testReuseAssessmentNestingAndCompatibility() throws {
    let engine = ReuseAssessmentEngine()

    // 1000 x 600 mm carbon steel plate, 10mm thick, with a central hole (400..600, 200..400)
    let outer = Polygon2D.rectangle(x: 0, y: 0, width: 1000, height: 600)
    let hole = Polygon2D.rectangle(x: 400, y: 200, width: 200, height: 200)
    let remnant = RemainingQuantityRecord(
        measurementId: "rem-001",
        shapeType: .steelPlate,
        status: .estimated,
        calibrationMethod: .referenceSquareMarker,
        contourGeometry: ContourGeometryMM(outerContour: outer.points, holes: [hole.points]),
        dimensions: MeasurementDimensions(boundingWidthMM: 1000, boundingHeightMM: 600, thicknessMM: 10.0),
        areaM2: 0.56,
        materialClass: .carbonSteel,
        materialGrade: "SS400",
        materialConfirmationStatus: .confirmed,
        densityKgPerM3: 7850
    )

    // Part: 250 x 180 mm carbon steel, 10 mm
    let partContour = CADPartContour(
        name: "bracket.dxf",
        format: .dxf,
        outerContourMM: Polygon2D.rectangle(width: 250, height: 180)
    )
    let compatiblePart = CADPartRequirement(
        partName: "ブラケットA",
        requiredMaterialClass: .carbonSteel,
        requiredThicknessMM: 10.0,
        contour: partContour
    )

    let constraints = ReuseNestingConstraints(
        kerfWidthMM: 5.0,
        edgeMarginMM: 10.0,
        safetyUncertaintyMarginMM: 5.0,
        allowedRotationsDeg: [0.0, 90.0],
        searchStepMM: 10.0
    )

    let assessment = engine.assess(remnant: remnant, part: compatiblePart, constraints: constraints)
    #expect(assessment.compatibilityStatus == .compatible)
    #expect(assessment.candidateCount >= 4)
    #expect(assessment.utilizationPercent > 0.0 && assessment.utilizationPercent <= 100.0)

    // Verify ZERO geometric constraint violations across all placements (outer, hole, mutual kerf)
    let edgeClearance = constraints.edgeMarginMM + constraints.safetyUncertaintyMarginMM
    for (idx, placement) in assessment.placements.enumerated() {
        #expect(outer.strictlyContains(placement.placedOuterPolygonMM, clearance: edgeClearance))
        #expect(!placement.placedOuterPolygonMM.overlapsOrViolatesClearance(with: hole, minClearance: edgeClearance))
        for j in (idx + 1)..<assessment.placements.count {
            let other = assessment.placements[j]
            #expect(!placement.placedOuterPolygonMM.overlapsOrViolatesClearance(
                with: other.placedOuterPolygonMM,
                minClearance: constraints.kerfWidthMM
            ))
        }
    }

    // Incompatible material (requires stainless on carbon steel remnant) -> 0 placements & incompatible
    let wrongMaterialPart = CADPartRequirement(
        partName: "SUSブラケット",
        requiredMaterialClass: .stainless,
        requiredThicknessMM: 10.0,
        contour: partContour
    )
    let wrongAssessment = engine.assess(remnant: remnant, part: wrongMaterialPart, constraints: constraints)
    #expect(wrongAssessment.compatibilityStatus == .incompatible)
    #expect(wrongAssessment.candidateCount == 0)

    // Unconfirmed remnant material -> requiresUserConfirmation (REU-03)
    var unconfirmedRemnant = remnant
    unconfirmedRemnant.materialConfirmationStatus = .candidate
    let unconfirmedAssessment = engine.assess(remnant: unconfirmedRemnant, part: compatiblePart, constraints: constraints)
    #expect(unconfirmedAssessment.compatibilityStatus == .requiresUserConfirmation)
}

// MARK: - AT-15 / AT-08 v1.0 JSON Backward Compatibility & v2.0 Round-Trip + OCR + CSV

@Test("AT-15: Existing v1.0 ScanRecord JSON without v2 fields decodes seamlessly")
func testV1ScanRecordBackwardCompatibility() throws {
    let dummyB64 = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]).base64EncodedString()
    let v1JSON = """
    {
      "schema_version": "1.0.0",
      "scan_id": "v1-legacy-scan-0001",
      "timestamp": "2026-12-15T10:00:00Z",
      "images": {
        "ambient_roi_jpeg_base64": "\(dummyB64)",
        "flash_roi_jpeg_base64": "\(dummyB64)",
        "image_format": "jpeg",
        "width": 16,
        "height": 16,
        "roi_normalized": {"x": 0.325, "y": 0.325, "width": 0.35, "height": 0.35}
      },
      "capture_conditions": {
        "exposure_lock": "locked",
        "white_balance_lock": "locked",
        "focus_lock": "locked",
        "flash_supported": true,
        "flash_fired": true,
        "constraints": []
      },
      "features": {
        "ambient": {
          "rgb": {"mean_r": 0.72, "mean_g": 0.43, "mean_b": 0.30},
          "mean_saturation": 0.58,
          "mean_luminance": 0.48,
          "clipped_white_ratio": 0.0,
          "pixel_count": 256
        },
        "flash": {
          "rgb": {"mean_r": 0.85, "mean_g": 0.52, "mean_b": 0.37},
          "mean_saturation": 0.56,
          "mean_luminance": 0.58,
          "clipped_white_ratio": 0.0,
          "pixel_count": 256
        },
        "flash_delta": {
          "luminance_delta": 0.10,
          "saturation_delta": -0.02,
          "r_delta": 0.13,
          "g_delta": 0.09,
          "b_delta": 0.07,
          "measurement_note": "sRGB/JPEG 中央ROIの画素統計差分（物理的な反射率ではありません）"
        },
        "magnetic_field": {
          "status": "not_measured",
          "baseline_micro_tesla": null,
          "specimen_micro_tesla": null,
          "delta_micro_tesla": null,
          "note": "未計測"
        }
      },
      "local_result": {
        "status": "succeeded",
        "predicted_class": "copper",
        "candidate_classes": ["copper"],
        "rationale": ["赤橙色"],
        "method": "rule_based_appearance_v1",
        "algorithm_version": "1.0.0",
        "inference_duration_ms": 0.5,
        "disclaimer": "一次推定です",
        "error_message": null
      },
      "ai_result": {
        "status": "not_requested",
        "predicted_class": null,
        "rationale": null,
        "observed_cues": [],
        "model": null,
        "response_duration_ms": null,
        "disclaimer": "一次推定です",
        "error_code": null,
        "error_message": null
      },
      "comparison": {
        "status": "not_comparable",
        "local_predicted_class": "copper",
        "ai_predicted_class": null,
        "summary_text": "外部AI未実行"
      },
      "ground_truth": {
        "status": "confirmed",
        "material_class": "copper",
        "note": "C1100",
        "updated_at": "2026-12-15T10:05:00Z"
      },
      "disclaimer": "一次推定です"
    }
    """.data(using: .utf8)!

    let decoded = try ScanRecordExporter().decode(from: v1JSON)
    #expect(decoded.scanId == "v1-legacy-scan-0001")
    #expect(decoded.schemaVersion == "1.0.0")
    #expect(decoded.mode == .identify)
    #expect(decoded.manualCorrections.isEmpty)
    #expect(decoded.groundTruth.materialClass == .copper)
}

@Test("AT-08 / QTY-15 / COM-09: Measurement JSON round-trip, OCR candidate parser, and CSV export")
func testMeasurementJSONRoundTripOCRAndCSV() throws {
    let record = RemainingQuantityRecord(
        measurementId: "meas-roundtrip-01",
        scanId: "scan-roundtrip-01",
        shapeType: .steelPlate,
        status: .estimated,
        calibrationMethod: .arucoMarker,
        markerSizeMM: 100.0,
        scaleMMPerPixel: 0.42,
        contourGeometry: ContourGeometryMM(outerContour: Polygon2D.rectangle(width: 2000, height: 1025).points),
        dimensions: MeasurementDimensions(boundingWidthMM: 2000, boundingHeightMM: 1025, thicknessMM: 10.0),
        areaM2: 2.05,
        estimatedWeightKg: 160.925,
        originalAreaM2: 3.0,
        remainingRatioPercent: 68.3333,
        materialClass: .carbonSteel,
        materialGrade: "SS400",
        materialConfirmationStatus: .confirmed,
        densityKgPerM3: 7850,
        sourceIdentifyScanId: "identify-scan-99",
        inputEvidences: [
            InputEvidence(field: "material_class", value: "carbon_steel", sourceType: .identifiedConfirmed, confirmed: true, sourceRef: "identify-scan-99")
        ],
        groundTruth: MeasurementGroundTruth(
            confirmationStatus: .confirmed,
            actualAreaM2: 2.04,
            actualWeightKg: 160.1,
            method: "台秤実測",
            instrument: "デジタル台秤 0.1kg"
        )
    )

    let exporter = MeasurementRecordExporter()
    let encoded = try exporter.encode(record)
    let decoded = try exporter.decode(from: encoded)
    #expect(decoded.measurementId == "meas-roundtrip-01")
    #expect(decoded.sourceIdentifyScanId == "identify-scan-99")
    #expect(decoded.groundTruth.actualWeightKg == 160.1)

    // OCR Parser (QTY-15)
    let ocr = MaterialLabelOCRParser().parse(text: "規格: SUS304  PL t=12.0mm  LOT: HT-2026-089  H-200x200x8x12")
    #expect(ocr.materialClassCandidate == .stainless)
    #expect(ocr.gradeCandidate == "SUS304")
    #expect(ocr.thicknessMMCandidate == 12.0)
    #expect(ocr.materialNumberCandidate == "HT-2026-089")
    #expect(ocr.sectionDesignationCandidate == "H-200X200X8X12")

    // CSV Export (COM-09)
    let csv = CSVExporter().exportMeasurementsCSV([record])
    #expect(csv.contains("measurement_id,scan_id,timestamp,shape_type"))
    #expect(csv.contains("meas-roundtrip-01"))
    #expect(csv.contains("160.925"))
}

// MARK: - AT-19 Idempotent Inventory Updates & Append-Only History

@Test("AT-19: Inventory ledger enforces confirmation, idempotency, optimistic concurrency, and immutable history")
func testIdempotentInventoryLedger() throws {
    var ledger = IdempotentInventoryLedger()
    let m1 = RemainingQuantityRecord(
        measurementId: "m-1",
        shapeType: .steelPlate,
        status: .estimated,
        areaM2: 2.05,
        estimatedWeightKg: 160.925
    )

    // 1. Unconfirmed commit is rejected
    #expect(throws: InventoryUpdateError.confirmationRequired) {
        _ = try ledger.commitMeasurement(
            materialId: "MAT-001",
            measurement: m1,
            storageLocation: "A-12",
            expectedVersion: 0,
            idempotencyKey: "key-1",
            userConfirmed: false
        )
    }

    // 2. First confirmed commit succeeds at version 1
    let e1 = try ledger.commitMeasurement(
        materialId: "MAT-001",
        measurement: m1,
        storageLocation: "A-12",
        expectedVersion: 0,
        idempotencyKey: "key-1",
        userConfirmed: true
    )
    #expect(e1.version == 1)
    #expect(ledger.history.count == 1)

    // 3. Replaying same idempotencyKey does NOT double-write or bump version
    let replay = try ledger.commitMeasurement(
        materialId: "MAT-001",
        measurement: m1,
        storageLocation: "A-12",
        expectedVersion: 0,
        idempotencyKey: "key-1",
        userConfirmed: true
    )
    #expect(replay == e1)
    #expect(ledger.history.count == 1)
    #expect(ledger.snapshots["MAT-001"]?.version == 1)

    // 4. Stale expectedVersion triggers conflict error (concurrent update protection)
    let m2 = RemainingQuantityRecord(
        measurementId: "m-2",
        shapeType: .steelPlate,
        status: .estimated,
        areaM2: 1.50,
        estimatedWeightKg: 117.75
    )
    #expect(throws: InventoryUpdateError.versionConflict(expected: 0, actual: 1)) {
        _ = try ledger.commitMeasurement(
            materialId: "MAT-001",
            measurement: m2,
            storageLocation: "A-12",
            expectedVersion: 0,
            idempotencyKey: "key-2",
            userConfirmed: true
        )
    }

    // 5. Updating with current expectedVersion = 1 appends version 2 and preserves version 1 in history
    let e2 = try ledger.commitMeasurement(
        materialId: "MAT-001",
        measurement: m2,
        storageLocation: "B-03",
        expectedVersion: 1,
        idempotencyKey: "key-2",
        userConfirmed: true
    )
    #expect(e2.version == 2)
    #expect(ledger.history.count == 2)
    #expect(ledger.history[0].measurementId == "m-1")
    #expect(ledger.history[1].measurementId == "m-2")
}
