import CoreGraphics
import Foundation
import MetalScannerCore
import SwiftUI
import UIKit

/// ViewModel for Remaining Quantity Measurement Mode (Phase 2..4: P0 Steel Plate + P1 Shapes + P2 Scrap).
@MainActor
public final class RemainingQuantityViewModel: ObservableObject {
    // Shape selection (QTY-01)
    @Published public var selectedShape: MaterialShapeType = .steelPlate
    @Published public var autoSuggestedShape: MaterialShapeType? = nil

    // Captured / Imported Photo
    @Published public var capturedImage: UIImage? = nil
    @Published public var capturedJPEGData: Data? = nil
    @Published public var isFromPhotoLibrary: Bool = false
    @Published public var isProcessingImage: Bool = false
    @Published public var retakeCount: Int = 0
    @Published public var lastProcessingDurationMs: Double? = nil

    // Marker Calibration & Contours (QTY-02, QTY-03)
    @Published public var calibrationMethod: CalibrationMethod = .uncalibrated
    @Published public var markerSizeMMText: String = "100"
    @Published public var markerCornersNormalized: [Point2D] = []
    @Published public var outerContourNormalized: [Point2D] = []
    @Published public var holesNormalized: [[Point2D]] = []
    @Published public var qualityReport: CaptureQualityReport? = nil
    @Published public var endFaceResult: EndFaceDetectionResult? = nil

    // Material, Density & Plate Parameters (QTY-06, QTY-07, COM-05)
    @Published public var selectedMasterId: String = ""
    @Published public var materialClass: MaterialClass? = nil
    @Published public var materialGrade: String = ""
    @Published public var materialConfirmationStatus: ConfirmationState = .unknown
    @Published public var materialSourceType: InputSourceType = .manualInput
    @Published public var sourceIdentifyScanId: String? = nil
    @Published public var densityKgPerM3Text: String = ""
    @Published public var thicknessMMText: String = ""
    @Published public var originalAreaM2Text: String = ""

    // P1 Shape Parameters (QTY-10, QTY-11)
    @Published public var selectedSectionStandardId: String = MaterialMasterCatalog.sectionSteelStandards.first?.id ?? ""
    @Published public var customUnitWeightText: String = ""
    @Published public var pieceLengthMText: String = "6.0"
    @Published public var pieceCountText: String = "1"
    @Published public var hiddenPiecesConfirmed: Bool = false
    @Published public var outerDiameterMMText: String = "100"
    @Published public var innerDiameterMMText: String = ""
    @Published public var wallThicknessMMText: String = "5.0"
    @Published public var pipeUsesWallThickness: Bool = true
    @Published public var coilOuterDiameterMMText: String = "1200"
    @Published public var coilCoreDiameterMMText: String = "508"
    @Published public var coilWidthMMText: String = "1000"
    @Published public var coilThicknessMMText: String = "2.0"
    @Published public var coilFillFactorText: String = "0.95"

    // P2 Scrap Exploratory Parameters (QTY-14)
    @Published public var scrapVolumeM3Text: String = ""
    @Published public var selectedScrapPresetId: String = MaterialMasterCatalog.scrapBulkDensityPresets.first?.id ?? ""
    @Published public var scrapDensityMinText: String = "1200"
    @Published public var scrapDensityMaxText: String = "2400"
    @Published public var scrapReferencePlaneNote: String = ""
    @Published public var scrapOccludedRegionNote: String = ""

    // OCR Candidate (QTY-15)
    @Published public var isRunningOCR: Bool = false
    @Published public var ocrCandidate: MaterialLabelOCRCandidate? = nil

    // Ground Truth (QTY-09)
    @Published public var gtConfirmed: Bool = false
    @Published public var gtActualAreaM2Text: String = ""
    @Published public var gtActualWeightKgText: String = ""
    @Published public var gtActualLengthMText: String = ""
    @Published public var gtActualCountText: String = ""
    @Published public var gtMethodText: String = ""
    @Published public var gtInstrumentText: String = ""
    @Published public var gtAccuracyText: String = ""
    @Published public var gtNoteText: String = ""

    // Metadata & Status
    @Published public var specimenIdInput: String = ""
    @Published public var currentRecord: RemainingQuantityRecord? = nil
    @Published public var manualCorrections: [ManualCorrectionEntry] = []
    @Published public var errorMessage: String? = nil
    @Published public var statusMessage: String? = nil
    @Published public var hasUnsavedChanges: Bool = false

    // Export URLs (COM-08, QTY-12)
    @Published public var exportedJSONURL: URL? = nil
    @Published public var exportedSVGURL: URL? = nil
    @Published public var exportedDXFURL: URL? = nil

    public let cameraService: CameraCaptureService
    public let historyStore: RecordHistoryStore
    public let deviceCapability: DeviceCapabilityReport

    private let featureExtractor = FeatureExtractor()
    private let segmenter = PlateContourSegmenter()
    private let qualityAnalyzer = CaptureQualityAnalyzer()
    private let calculator = QuantityCalculator()
    private let cadExporter = ContourCADExporter()
    private let ocrService = MaterialLabelOCRService()

    public init(
        cameraService: CameraCaptureService,
        historyStore: RecordHistoryStore,
        deviceCapability: DeviceCapabilityReport
    ) {
        self.cameraService = cameraService
        self.historyStore = historyStore
        self.deviceCapability = deviceCapability
    }

    // MARK: - Material Handoff & Master Selection (COM-05, QTY-06)

    public func applyHandedOffMaterial(_ payload: MaterialHandoffPayload) {
        let prev = materialClass?.rawValue
        materialClass = payload.materialClass
        materialGrade = payload.grade ?? payload.materialClass.representativeExamples
        materialConfirmationStatus = .confirmed
        materialSourceType = .identifiedConfirmed
        sourceIdentifyScanId = payload.sourceScanId
        if let rho = payload.densityKgPerM3 {
            densityKgPerM3Text = String(format: "%.0f", rho)
        }
        selectedMasterId = MaterialMasterCatalog.defaultEntry(for: payload.materialClass)?.id ?? ""
        manualCorrections.append(ManualCorrectionEntry(
            field: "material_class",
            previousValue: prev,
            newValue: payload.materialClass.rawValue,
            statusAfter: .confirmed,
            reason: "材質識別モード（scan_id=\(payload.sourceScanId)）から明示引継ぎ"
        ))
        statusMessage = "材質識別（\(payload.materialClass.displayNameJa)）を引き継ぎました（元ID: \(payload.sourceScanId.prefix(8))）。"
        hasUnsavedChanges = true
        recomputeMeasurement()
    }

    public func selectMaterialMaster(id: String) {
        guard let entry = MaterialMasterCatalog.entry(forId: id) else { return }
        let prev = materialGrade.isEmpty ? materialClass?.rawValue : materialGrade
        selectedMasterId = entry.id
        materialClass = entry.materialClass
        materialGrade = entry.grade
        densityKgPerM3Text = String(format: "%.0f", entry.densityKgPerM3)
        materialConfirmationStatus = .confirmed
        materialSourceType = .materialMaster
        sourceIdentifyScanId = nil
        manualCorrections.append(ManualCorrectionEntry(
            field: "material_master",
            previousValue: prev,
            newValue: "\(entry.grade) (\(Int(entry.densityKgPerM3)) kg/m³)",
            statusAfter: .confirmed,
            reason: "材料マスターから選択"
        ))
        hasUnsavedChanges = true
        recomputeMeasurement()
    }

    public func selectShape(_ shape: MaterialShapeType) {
        guard shape != selectedShape else { return }
        let prev = selectedShape.rawValue
        selectedShape = shape
        if autoSuggestedShape != nil && autoSuggestedShape != shape {
            manualCorrections.append(ManualCorrectionEntry(
                field: "shape_type",
                previousValue: prev,
                newValue: shape.rawValue,
                statusAfter: .confirmed,
                reason: "自動候補からの手動切替"
            ))
        }
        hasUnsavedChanges = true
        recomputeMeasurement()
    }

    // MARK: - Capture & Existing Photo Import (COM-03, COM-09, QTY-02..04)

    public func capturePhotoFromCamera() async {
        guard !isProcessingImage else { return }
        isProcessingImage = true
        errorMessage = nil
        statusMessage = nil
        defer { isProcessingImage = false }

        do {
            let output = try await cameraService.captureFullFramePhoto(maxDimension: 1280)
            if capturedImage != nil { retakeCount += 1 }
            isFromPhotoLibrary = false
            capturedImage = UIImage(cgImage: output.cgImage)
            capturedJPEGData = output.jpegData
            await analyzeCapturedCGImage(output.cgImage, missingScaleMetadata: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func importExistingPhotoData(_ data: Data) async {
        guard !isProcessingImage else { return }
        isProcessingImage = true
        errorMessage = nil
        statusMessage = nil
        defer { isProcessingImage = false }

        guard let uiImg = UIImage(data: data),
              let cg = renderUprightCGImage(uiImg) else {
            errorMessage = "選択された写真を読み込めませんでした。"
            return
        }
        if capturedImage != nil { retakeCount += 1 }
        isFromPhotoLibrary = true
        capturedImage = UIImage(cgImage: cg)
        capturedJPEGData = UIImage(cgImage: cg).jpegData(compressionQuality: 0.85)
        await analyzeCapturedCGImage(cg, missingScaleMetadata: true)
    }

    private func analyzeCapturedCGImage(_ cgImage: CGImage, missingScaleMetadata: Bool) async {
        let extractor = self.featureExtractor
        let seg = self.segmenter
        let qa = self.qualityAnalyzer
        let activeShape = self.selectedShape

        let analysis = await Task.detached(priority: .userInitiated) { () -> (PlateSegmentationResult, CaptureQualityReport, EndFaceDetectionResult?)? in
            guard let buffer = try? extractor.makeRGBABuffer(from: cgImage, maxDimension: 320) else {
                return nil
            }
            let plateSeg = seg.segmentPlate(from: buffer)
            let quality = qa.analyze(
                buffer: buffer,
                touchesImageBorder: plateSeg.touchesImageBorder,
                markerDetected: plateSeg.markerCornersNormalized != nil,
                missingScaleMetadata: missingScaleMetadata
            )
            let endFaces: EndFaceDetectionResult? = (activeShape == .pipe || activeShape == .roundBar)
                ? seg.detectEndFaceCandidates(in: buffer)
                : nil
            return (plateSeg, quality, endFaces)
        }.value

        guard let (plateSeg, quality, endFaces) = analysis else {
            errorMessage = "画像の解析バッファ作成に失敗しました。"
            return
        }

        lastProcessingDurationMs = plateSeg.processingDurationMs
        qualityReport = quality
        autoSuggestedShape = plateSeg.suggestedShape
        endFaceResult = endFaces

        if let endFaces, !endFaces.candidates.isEmpty {
            pieceCountText = "\(endFaces.candidates.count)"
            hiddenPiecesConfirmed = false
        }

        if let detectedMarker = plateSeg.markerCornersNormalized {
            markerCornersNormalized = detectedMarker
            calibrationMethod = .referenceSquareMarker
        } else {
            // Do NOT auto-confirm scale when marker is absent (QTY-02, AT-12)
            markerCornersNormalized = []
            calibrationMethod = .uncalibrated
        }

        if let outer = plateSeg.outerContourNormalized {
            outerContourNormalized = outer.points
        } else {
            // Provide editable fallback polygon only when user explicitly edits; keep uncalibrated until marker set
            outerContourNormalized = [
                Point2D(x: 0.20, y: 0.20),
                Point2D(x: 0.80, y: 0.20),
                Point2D(x: 0.80, y: 0.80),
                Point2D(x: 0.20, y: 0.80)
            ]
        }
        holesNormalized = plateSeg.holesNormalized.map(\.points)
        hasUnsavedChanges = true
        recomputeMeasurement()
    }

    // MARK: - Interactive Manual Calibration & Contour Edits (QTY-02, QTY-03, AT-11)

    public func placeDefaultManualMarkerQuad() {
        markerCornersNormalized = [
            Point2D(x: 0.08, y: 0.08),
            Point2D(x: 0.26, y: 0.08),
            Point2D(x: 0.26, y: 0.26),
            Point2D(x: 0.08, y: 0.26)
        ]
        calibrationMethod = .referenceSquareMarker
        manualCorrections.append(ManualCorrectionEntry(
            field: "marker_corners",
            previousValue: "uncalibrated",
            newValue: "manual_4_corners",
            statusAfter: .confirmed,
            reason: "基準マーカー4隅を手動配置"
        ))
        hasUnsavedChanges = true
        recomputeMeasurement()
    }

    public func clearCalibrationMarker() {
        markerCornersNormalized = []
        calibrationMethod = .uncalibrated
        hasUnsavedChanges = true
        recomputeMeasurement()
    }

    public func updateMarkerCorner(index: Int, to normalizedPoint: Point2D) {
        guard markerCornersNormalized.indices.contains(index) else { return }
        markerCornersNormalized[index] = clampNormalized(normalizedPoint)
        calibrationMethod = .referenceSquareMarker
        hasUnsavedChanges = true
        recomputeMeasurement()
    }

    public func updateOuterVertex(index: Int, to normalizedPoint: Point2D) {
        guard outerContourNormalized.indices.contains(index) else { return }
        outerContourNormalized[index] = clampNormalized(normalizedPoint)
        hasUnsavedChanges = true
        recomputeMeasurement()
    }

    public func addEditableHole() {
        let hole = [
            Point2D(x: 0.44, y: 0.44),
            Point2D(x: 0.56, y: 0.44),
            Point2D(x: 0.56, y: 0.56),
            Point2D(x: 0.44, y: 0.56)
        ]
        holesNormalized.append(hole)
        manualCorrections.append(ManualCorrectionEntry(
            field: "holes",
            previousValue: "\(holesNormalized.count - 1)",
            newValue: "\(holesNormalized.count)",
            statusAfter: .confirmed,
            reason: "内部穴を手動追加"
        ))
        hasUnsavedChanges = true
        recomputeMeasurement()
    }

    public func removeLastHole() {
        guard !holesNormalized.isEmpty else { return }
        holesNormalized.removeLast()
        hasUnsavedChanges = true
        recomputeMeasurement()
    }

    public func updateHoleVertex(holeIndex: Int, vertexIndex: Int, to normalizedPoint: Point2D) {
        guard holesNormalized.indices.contains(holeIndex),
              holesNormalized[holeIndex].indices.contains(vertexIndex) else { return }
        holesNormalized[holeIndex][vertexIndex] = clampNormalized(normalizedPoint)
        hasUnsavedChanges = true
        recomputeMeasurement()
    }

    // MARK: - OCR Label Reading (QTY-15)

    public func runOCRLabelRecognition() async {
        guard let cgImage = capturedImage?.cgImage else {
            errorMessage = "先にラベルが写った写真を撮影または選択してください。"
            return
        }
        isRunningOCR = true
        errorMessage = nil
        defer { isRunningOCR = false }

        do {
            let candidate = try await ocrService.recognizeLabel(in: cgImage)
            ocrCandidate = candidate
            if candidate.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                statusMessage = "OCRで文字を検出できませんでした。"
            } else {
                statusMessage = "ラベル候補を抽出しました。内容を確認し「候補を採用」を押してください。"
            }
        } catch {
            errorMessage = "OCR解析に失敗しました: \(error.localizedDescription)"
        }
    }

    public func adoptOCRCandidate() {
        guard let cand = ocrCandidate else { return }
        if let cls = cand.materialClassCandidate {
            materialClass = cls
            materialGrade = cand.gradeCandidate ?? cls.representativeExamples
            if let rho = MaterialMasterCatalog.defaultDensityKgPerM3(for: cls) {
                densityKgPerM3Text = String(format: "%.0f", rho)
            }
            materialConfirmationStatus = .confirmed
            materialSourceType = .ocrCandidate
        }
        if let t = cand.thicknessMMCandidate {
            thicknessMMText = String(format: "%.1f", t)
        }
        if let matNo = cand.materialNumberCandidate {
            specimenIdInput = matNo
        }
        manualCorrections.append(ManualCorrectionEntry(
            field: "ocr_adoption",
            previousValue: nil,
            newValue: "\(cand.gradeCandidate ?? "-") / t=\(cand.thicknessMMCandidate.map { String($0) } ?? "-")",
            statusAfter: .confirmed,
            reason: "OCR候補を利用者確認のうえ採用"
        ))
        ocrCandidate = nil
        statusMessage = "OCR候補を確認済み入力として採用しました。"
        hasUnsavedChanges = true
        recomputeMeasurement()
    }

    // MARK: - Calculation Engine Integration (Req 6.3, AT-12, AT-13, AT-16)

    public func recomputeMeasurement() {
        errorMessage = nil
        exportedJSONURL = nil
        exportedSVGURL = nil
        exportedDXFURL = nil

        let density = parsePositiveDouble(densityKgPerM3Text)
        let thickness = parsePositiveDouble(thicknessMMText)
        let originalArea = parsePositiveDouble(originalAreaM2Text)

        var evidences: [InputEvidence] = []
        if let mat = materialClass {
            evidences.append(InputEvidence(
                field: "material_class",
                value: mat.rawValue,
                sourceType: materialSourceType,
                confirmed: materialConfirmationStatus == .confirmed,
                sourceRef: sourceIdentifyScanId ?? (selectedMasterId.isEmpty ? nil : selectedMasterId)
            ))
        }
        if let rho = density {
            evidences.append(InputEvidence(
                field: "density",
                value: String(format: "%.1f", rho),
                unit: "kg/m³",
                sourceType: materialSourceType,
                confirmed: materialConfirmationStatus == .confirmed,
                sourceRef: selectedMasterId.isEmpty ? nil : selectedMasterId
            ))
        }

        let imageWidth = capturedImage?.cgImage?.width ?? 1000
        let imageHeight = capturedImage?.cgImage?.height ?? 1000

        do {
            switch selectedShape {
            case .steelPlate:
                let markerMM = parsePositiveDouble(markerSizeMMText)
                let homography: PlanarHomography?
                if calibrationMethod != .uncalibrated,
                   markerCornersNormalized.count == 4,
                   let mSize = markerMM {
                    let pixelCorners = markerCornersNormalized.map {
                        Point2D(x: $0.x * Double(imageWidth), y: $0.y * Double(imageHeight))
                    }
                    homography = try? PlanarHomography.fromReferenceRectangle(
                        imageCorners: pixelCorners,
                        widthMM: mSize,
                        heightMM: mSize
                    )
                } else {
                    homography = nil
                }

                let isCalibrated = (homography != nil)
                var outerMM: Polygon2D? = nil
                var holesMM: [Polygon2D] = []
                var extraWarnings: [String] = []

                if let h = homography, outerContourNormalized.count >= 3 {
                    let outerPx = Polygon2D(points: outerContourNormalized.map {
                        Point2D(x: $0.x * Double(imageWidth), y: $0.y * Double(imageHeight))
                    })
                    outerMM = h.transform(outerPx)?.normalizedToOrigin()
                    for holePts in holesNormalized where holePts.count >= 3 {
                        let holePx = Polygon2D(points: holePts.map {
                            Point2D(x: $0.x * Double(imageWidth), y: $0.y * Double(imageHeight))
                        })
                        if let rawOuter = h.transform(outerPx), let mappedHole = h.transform(holePx) {
                            let bb = rawOuter.boundingBox()
                            holesMM.append(mappedHole.translated(dx: -bb.minX, dy: -bb.minY))
                        }
                    }
                    if h.perspectiveSkewRatio > 1.75 {
                        extraWarnings.append("透視歪み比が大きめです（\(String(format: "%.2f", h.perspectiveSkewRatio))）。正対撮影を推奨します。")
                    }
                    evidences.append(InputEvidence(
                        field: "scale_marker",
                        value: String(format: "%.1f", markerMM ?? 0),
                        unit: "mm",
                        sourceType: .imageMeasurement,
                        confirmed: true
                    ))
                } else {
                    extraWarnings.append("基準マーカーが未校正のため、実寸面積および重量は確定されません。")
                }

                if let t = thickness {
                    evidences.append(InputEvidence(field: "thickness", value: String(format: "%.2f", t), unit: "mm", sourceType: .manualInput, confirmed: true))
                }

                let calcResult: SteelPlateCalculationResult
                if let outerMM, isCalibrated {
                    calcResult = try calculator.calculateSteelPlate(
                        outerContourMM: outerMM,
                        holesMM: holesMM,
                        thicknessMM: thickness,
                        densityKgPerM3: density,
                        originalAreaM2: originalArea,
                        isCalibrated: true
                    )
                } else {
                    calcResult = try calculator.calculateSteelPlateFromArea(
                        areaM2: nil,
                        thicknessMM: thickness,
                        densityKgPerM3: density,
                        originalAreaM2: originalArea,
                        isCalibrated: false
                    )
                }

                let contourGeo: ContourGeometryMM? = outerMM.map {
                    ContourGeometryMM(outerContour: $0.points, holes: holesMM.map(\.points))
                }

                currentRecord = buildRecord(
                    shapeType: .steelPlate,
                    status: calcResult.status,
                    calibrationMethod: isCalibrated ? calibrationMethod : .uncalibrated,
                    markerSizeMM: markerMM,
                    scaleMMPerPixel: homography?.estimatedMMPerUnit,
                    homographyMatrix: homography?.matrix,
                    contourGeometry: contourGeo,
                    dimensions: MeasurementDimensions(
                        boundingWidthMM: calcResult.boundingWidthMM,
                        boundingHeightMM: calcResult.boundingHeightMM,
                        thicknessMM: thickness
                    ),
                    areaM2: isCalibrated ? calcResult.netAreaM2 : nil,
                    outerAreaM2: isCalibrated ? calcResult.outerAreaM2 : nil,
                    holesAreaM2: isCalibrated ? calcResult.holesAreaM2 : nil,
                    estimatedWeightKg: calcResult.estimatedWeightKg,
                    originalAreaM2: originalArea,
                    remainingRatioPercent: calcResult.remainingRatioPercent,
                    density: density,
                    warnings: extraWarnings + calcResult.warnings + calcResult.missingInputs.map { "不足入力: \($0)" },
                    evidences: evidences
                )

            case .sectionSteel:
                let lengthM = try requirePositive(pieceLengthMText, field: "長さ (m)")
                let count = try requirePositiveInt(pieceCountText, field: "本数")
                let std = MaterialMasterCatalog.sectionSteelStandards.first { $0.id == selectedSectionStandardId }
                let unitWeight = parsePositiveDouble(customUnitWeightText) ?? std?.unitWeightKgPerM
                let res = try calculator.calculateSectionSteel(lengthM: lengthM, count: count, unitWeightKgPerM: unitWeight)
                evidences.append(InputEvidence(field: "section_standard", value: std?.designation ?? "手動入力", sourceType: .materialMaster, confirmed: true))
                evidences.append(InputEvidence(field: "length", value: String(format: "%.2f", lengthM), unit: "m", sourceType: .manualInput, confirmed: true))
                evidences.append(InputEvidence(field: "count", value: "\(count)", unit: "本", sourceType: .manualInput, confirmed: hiddenPiecesConfirmed))
                var warns = res.missingInputs.map { "不足入力: \($0)" }
                if !hiddenPiecesConfirmed {
                    warns.append("隠れた本数・奥行き長さが未確認です。現物確認チェックを入れてください。")
                }
                currentRecord = buildRecord(
                    shapeType: .sectionSteel,
                    status: res.status,
                    calibrationMethod: .knownStandardDimension,
                    dimensions: MeasurementDimensions(
                        lengthM: lengthM,
                        unitWeightKgPerM: unitWeight,
                        sectionDesignation: std?.designation
                    ),
                    count: res.count,
                    totalLengthM: res.totalLengthM,
                    estimatedWeightKg: res.estimatedWeightKg,
                    density: density,
                    warnings: warns,
                    evidences: evidences
                )

            case .roundBar:
                let dMM = try requirePositive(outerDiameterMMText, field: "直径 (mm)")
                let lengthM = try requirePositive(pieceLengthMText, field: "長さ (m)")
                let count = try requirePositiveInt(pieceCountText, field: "本数")
                let res = try calculator.calculateRoundBar(
                    diameterMM: dMM,
                    lengthsM: Array(repeating: lengthM, count: count),
                    densityKgPerM3: density
                )
                var warns = res.missingInputs.map { "不足入力: \($0)" }
                if !hiddenPiecesConfirmed {
                    warns.append("死角の本数・長さが未確認です（全端面可視でない場合は手動確認必須）。")
                }
                currentRecord = buildRecord(
                    shapeType: .roundBar,
                    status: res.status,
                    calibrationMethod: .manualScale,
                    dimensions: MeasurementDimensions(lengthM: lengthM, outerDiameterMM: dMM),
                    count: res.count,
                    volumeM3: res.volumeM3,
                    totalLengthM: res.totalLengthM,
                    estimatedWeightKg: res.estimatedWeightKg,
                    density: density,
                    warnings: warns,
                    evidences: evidences
                )

            case .pipe:
                let outerD = try requirePositive(outerDiameterMMText, field: "外径 (mm)")
                let lengthM = try requirePositive(pieceLengthMText, field: "長さ (m)")
                let count = try requirePositiveInt(pieceCountText, field: "本数")
                let innerD = pipeUsesWallThickness ? nil : try requirePositive(innerDiameterMMText, field: "内径 (mm)")
                let wallT = pipeUsesWallThickness ? try requirePositive(wallThicknessMMText, field: "肉厚 (mm)") : nil
                let res = try calculator.calculatePipe(
                    outerDiameterMM: outerD,
                    innerDiameterMM: innerD,
                    wallThicknessMM: wallT,
                    lengthsM: Array(repeating: lengthM, count: count),
                    densityKgPerM3: density
                )
                var warns = res.missingInputs.map { "不足入力: \($0)" }
                if !hiddenPiecesConfirmed {
                    warns.append("死角の本数・長さが未確認です（可視端面以外の本数は必ず確認してください）。")
                }
                currentRecord = buildRecord(
                    shapeType: .pipe,
                    status: res.status,
                    calibrationMethod: .manualScale,
                    dimensions: MeasurementDimensions(
                        lengthM: lengthM,
                        outerDiameterMM: outerD,
                        innerDiameterMM: res.resolvedInnerDiameterMM,
                        wallThicknessMM: wallT
                    ),
                    count: res.count,
                    volumeM3: res.volumeM3,
                    totalLengthM: res.totalLengthM,
                    estimatedWeightKg: res.estimatedWeightKg,
                    density: density,
                    warnings: warns,
                    evidences: evidences
                )

            case .metalCoil:
                let outerD = try requirePositive(coilOuterDiameterMMText, field: "コイル外径 (mm)")
                let coreD = try requirePositive(coilCoreDiameterMMText, field: "巻芯外径 (mm)")
                let widthMM = try requirePositive(coilWidthMMText, field: "幅 (mm)")
                let tMM = parsePositiveDouble(coilThicknessMMText)
                let fill = try requirePositive(coilFillFactorText, field: "充填率")
                let res = try calculator.calculateMetalCoil(
                    outerDiameterMM: outerD,
                    coreDiameterMM: coreD,
                    widthMM: widthMM,
                    thicknessMM: tMM,
                    fillFactor: fill,
                    densityKgPerM3: density
                )
                currentRecord = buildRecord(
                    shapeType: .metalCoil,
                    status: res.status,
                    calibrationMethod: .manualScale,
                    dimensions: MeasurementDimensions(
                        thicknessMM: tMM,
                        outerDiameterMM: outerD,
                        coreDiameterMM: coreD,
                        coilWidthMM: widthMM,
                        fillFactor: fill
                    ),
                    volumeM3: res.volumeM3,
                    unrolledLengthM: res.unrolledLengthM,
                    estimatedWeightKg: res.estimatedWeightKg,
                    density: density,
                    warnings: res.missingInputs.map { "不足入力: \($0)" },
                    evidences: evidences
                )

            case .metalScrap:
                let vol = try requirePositive(scrapVolumeM3Text, field: "堆積体積 (m³)")
                let minRho = try requirePositive(scrapDensityMinText, field: "かさ密度下限 (kg/m³)")
                let maxRho = try requirePositive(scrapDensityMaxText, field: "かさ密度上限 (kg/m³)")
                let res = try calculator.calculateMetalScrap(
                    bulkVolumeM3: vol,
                    bulkDensityMinKgPerM3: minRho,
                    bulkDensityMaxKgPerM3: maxRho
                )
                currentRecord = buildRecord(
                    shapeType: .metalScrap,
                    status: res.status,
                    calibrationMethod: deviceCapability.isLiDARSceneReconstructionSupported ? .arkitLidar : .manualScale,
                    dimensions: MeasurementDimensions(
                        bulkDensityMinKgPerM3: minRho,
                        bulkDensityMaxKgPerM3: maxRho,
                        referencePlaneNote: scrapReferencePlaneNote.isEmpty ? nil : scrapReferencePlaneNote,
                        occludedRegionNote: scrapOccludedRegionNote.isEmpty ? nil : scrapOccludedRegionNote
                    ),
                    volumeM3: res.bulkVolumeM3,
                    weightRangeMinKg: res.weightRangeMinKg,
                    weightRangeMaxKg: res.weightRangeMaxKg,
                    density: nil,
                    warnings: ["P2 探索計測: 空隙率・かさ密度仮定により誤差が大きくなり得ます。範囲推定として扱ってください。"],
                    evidences: evidences
                )
            }
        } catch {
            errorMessage = error.localizedDescription
            currentRecord = nil
        }
    }

    // MARK: - Save & Export (COM-08, QTY-09, QTY-12)

    public func saveCurrentRecordToHistory() {
        recomputeMeasurement()
        guard var rec = currentRecord else { return }
        rec.groundTruth = buildGroundTruth()
        currentRecord = rec
        historyStore.saveMeasurement(rec)
        hasUnsavedChanges = false
        statusMessage = "計測記録（\(rec.shapeType.displayNameJa)）を履歴に保存しました。"
    }

    public func prepareJSONExport() {
        saveCurrentRecordToHistory()
        guard let rec = currentRecord else { return }
        do {
            exportedJSONURL = try historyStore.exportMeasurementJSONFile(rec)
            statusMessage = "JSONファイルを生成・検証しました。"
        } catch {
            errorMessage = "JSON出力に失敗しました: \(error.localizedDescription)"
        }
    }

    public func prepareCADExports() {
        saveCurrentRecordToHistory()
        guard let rec = currentRecord, let geo = rec.contourGeometry else {
            errorMessage = "SVG/DXF出力には校正済みの鋼板輪郭データが必要です。"
            return
        }
        do {
            let svg = try cadExporter.exportSVG(geometry: geo, measurementId: rec.measurementId)
            let dxf = try cadExporter.exportDXF(geometry: geo, measurementId: rec.measurementId)
            let shortId = String(rec.measurementId.prefix(8))
            let svgURL = FileManager.default.temporaryDirectory.appendingPathComponent("remnant_\(shortId).svg")
            let dxfURL = FileManager.default.temporaryDirectory.appendingPathComponent("remnant_\(shortId).dxf")
            try svg.write(to: svgURL, atomically: true, encoding: .utf8)
            try dxf.write(to: dxfURL, atomically: true, encoding: .utf8)
            exportedSVGURL = svgURL
            exportedDXFURL = dxfURL
            statusMessage = "mm単位のSVGおよびDXFファイルを生成しました。"
        } catch {
            errorMessage = "CAD出力に失敗しました: \(error.localizedDescription)"
        }
    }

    public func discardUnsavedChanges() {
        capturedImage = nil
        capturedJPEGData = nil
        markerCornersNormalized = []
        outerContourNormalized = []
        holesNormalized = []
        calibrationMethod = .uncalibrated
        qualityReport = nil
        endFaceResult = nil
        ocrCandidate = nil
        currentRecord = nil
        manualCorrections = []
        exportedJSONURL = nil
        exportedSVGURL = nil
        exportedDXFURL = nil
        errorMessage = nil
        statusMessage = nil
        hasUnsavedChanges = false
    }

    // MARK: - Helpers

    private func buildRecord(
        shapeType: MaterialShapeType,
        status: MeasurementStatus,
        calibrationMethod: CalibrationMethod,
        markerSizeMM: Double? = nil,
        scaleMMPerPixel: Double? = nil,
        homographyMatrix: [Double]? = nil,
        contourGeometry: ContourGeometryMM? = nil,
        dimensions: MeasurementDimensions,
        count: Int? = nil,
        areaM2: Double? = nil,
        outerAreaM2: Double? = nil,
        holesAreaM2: Double? = nil,
        volumeM3: Double? = nil,
        totalLengthM: Double? = nil,
        unrolledLengthM: Double? = nil,
        estimatedWeightKg: Double? = nil,
        weightRangeMinKg: Double? = nil,
        weightRangeMaxKg: Double? = nil,
        originalAreaM2: Double? = nil,
        remainingRatioPercent: Double? = nil,
        density: Double?,
        warnings: [String],
        evidences: [InputEvidence]
    ) -> RemainingQuantityRecord {
        let provenance = ProvenanceRecord(
            specimenId: specimenIdInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : specimenIdInput.trimmingCharacters(in: .whitespacesAndNewlines),
            deviceModel: UIDevice.current.model,
            osVersion: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2.0"
        )
        return RemainingQuantityRecord(
            measurementId: currentRecord?.measurementId ?? UUID().uuidString.lowercased(),
            scanId: currentRecord?.scanId ?? UUID().uuidString.lowercased(),
            shapeType: shapeType,
            status: status,
            calibrationMethod: calibrationMethod,
            markerSizeMM: markerSizeMM,
            scaleMMPerPixel: scaleMMPerPixel,
            homographyMatrix: homographyMatrix,
            contourGeometry: contourGeometry,
            dimensions: dimensions,
            count: count,
            areaM2: areaM2,
            outerAreaM2: outerAreaM2,
            holesAreaM2: holesAreaM2,
            volumeM3: volumeM3,
            totalLengthM: totalLengthM,
            unrolledLengthM: unrolledLengthM,
            estimatedWeightKg: estimatedWeightKg,
            weightRangeMinKg: weightRangeMinKg,
            weightRangeMaxKg: weightRangeMaxKg,
            originalAreaM2: originalAreaM2,
            remainingRatioPercent: remainingRatioPercent,
            materialId: selectedMasterId.isEmpty ? nil : selectedMasterId,
            materialClass: materialClass,
            materialGrade: materialGrade.isEmpty ? nil : materialGrade,
            materialConfirmationStatus: materialConfirmationStatus,
            densityKgPerM3: density,
            sourceIdentifyScanId: sourceIdentifyScanId,
            processingDurationMs: lastProcessingDurationMs,
            uncertaintyNote: "一次推定値（精度保証ではありません。撮影距離・角度・板厚・密度誤差が伝播します）",
            warnings: warnings,
            qualityReport: qualityReport,
            inputEvidences: evidences,
            manualCorrections: manualCorrections,
            groundTruth: buildGroundTruth(),
            imageBase64: capturedJPEGData?.base64EncodedString(),
            imageWidth: capturedImage?.cgImage?.width,
            imageHeight: capturedImage?.cgImage?.height,
            provenance: provenance,
            retakeCount: retakeCount
        )
    }

    private func buildGroundTruth() -> MeasurementGroundTruth {
        guard gtConfirmed else { return .unconfirmed }
        return MeasurementGroundTruth(
            confirmationStatus: .confirmed,
            actualAreaM2: parsePositiveDouble(gtActualAreaM2Text),
            actualLengthM: parsePositiveDouble(gtActualLengthMText),
            actualWeightKg: parsePositiveDouble(gtActualWeightKgText),
            actualCount: Int(gtActualCountText.trimmingCharacters(in: .whitespacesAndNewlines)),
            method: gtMethodText.isEmpty ? nil : gtMethodText,
            instrument: gtInstrumentText.isEmpty ? nil : gtInstrumentText,
            instrumentAccuracy: gtAccuracyText.isEmpty ? nil : gtAccuracyText,
            note: gtNoteText.isEmpty ? nil : gtNoteText,
            updatedAt: Date()
        )
    }

    private func parsePositiveDouble(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let v = Double(trimmed), v > 0, v.isFinite else { return nil }
        return v
    }

    private func requirePositive(_ text: String, field: String) throws -> Double {
        guard let v = parsePositiveDouble(text) else {
            throw QuantityCalculationError.nonPositiveDimension(field: field)
        }
        return v
    }

    private func requirePositiveInt(_ text: String, field: String) throws -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let v = Int(trimmed), v > 0 else {
            throw QuantityCalculationError.invalidCount
        }
        return v
    }

    private func clampNormalized(_ p: Point2D) -> Point2D {
        Point2D(x: min(1.0, max(0.0, p.x)), y: min(1.0, max(0.0, p.y)))
    }

    private func renderUprightCGImage(_ image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cg = image.cgImage {
            return cg
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }.cgImage
    }
}
