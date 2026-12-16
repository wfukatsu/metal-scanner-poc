import MetalScannerCore
import PhotosUI
import SwiftUI

/// Remaining Quantity Measurement Mode UI (Phase 2..4: P0 Steel Plate + P1 Shapes + P2 Scrap).
public struct RemainingQuantityView: View {
    @ObservedObject var viewModel: RemainingQuantityViewModel
    @ObservedObject var camera: CameraCaptureService

    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var editLayer: PlateContourOverlayView.ContourEditLayer = .marker
    @State private var showCameraPreview: Bool = true

    public init(viewModel: RemainingQuantityViewModel) {
        self.viewModel = viewModel
        self.camera = viewModel.cameraService
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                shapeSelectorCard

                captureAndOverlayCard

                if let quality = viewModel.qualityReport, !quality.warnings.isEmpty {
                    captureQualityCard(quality)
                }

                if let ocr = viewModel.ocrCandidate {
                    ocrCandidateCard(ocr)
                }

                if viewModel.selectedShape == .steelPlate {
                    plateCalibrationControlsCard
                }

                materialAndShapeInputsCard

                if let error = viewModel.errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.red.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                if let status = viewModel.statusMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(status)
                            .font(.footnote)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.green.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                if let record = viewModel.currentRecord {
                    measurementResultCard(record)
                }

                groundTruthCard

                saveAndExportCard

                disclaimerBanner
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .task {
            await camera.refreshPermissionAndStartIfAuthorized()
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    await viewModel.importExistingPhotoData(data)
                    showCameraPreview = false
                }
            }
        }
    }

    // MARK: - 1. Shape Selector (QTY-01)

    private var shapeSelectorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("1. 材料形状を選択", systemImage: "cube.transparent")
                    .font(.subheadline.bold())
                Spacer()
                Text(viewModel.selectedShape.priorityLabel)
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.16))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
            }

            if let suggested = viewModel.autoSuggestedShape, suggested != viewModel.selectedShape {
                HStack {
                    Text("画像からの自動候補: \(suggested.displayNameJa)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("候補を採用") {
                        viewModel.selectShape(suggested)
                    }
                    .font(.caption.bold())
                    .buttonStyle(.bordered)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MaterialShapeType.allCases) { shape in
                        let selected = viewModel.selectedShape == shape
                        Button {
                            viewModel.selectShape(shape)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: shape.systemImage)
                                Text(shape.displayNameJa)
                                    .font(.caption.bold())
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(selected ? Color.accentColor : Color(.tertiarySystemBackground))
                            .foregroundStyle(selected ? .white : .primary)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Text(viewModel.selectedShape.captureGuideJa)
                .font(.caption)
                .foregroundStyle(.secondary)

            Label(viewModel.deviceCapability.summaryJa, systemImage: viewModel.deviceCapability.isLiDARSceneReconstructionSupported ? "arkit" : "viewfinder")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 2. Camera / Existing Photo + Interactive Contour Overlay (COM-03, COM-09, QTY-02, QTY-03)

    private var captureAndOverlayCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("2. 撮影・写真読込と輪郭補正", systemImage: "camera.metering.matrix")
                    .font(.subheadline.bold())
                Spacer()
                if viewModel.capturedImage != nil {
                    Button(showCameraPreview ? "編集表示へ" : "カメラへ") {
                        showCameraPreview.toggle()
                    }
                    .font(.caption.bold())
                }
            }

            if showCameraPreview || viewModel.capturedImage == nil {
                if camera.permissionState == .authorized {
                    CameraPreviewView(previewLayer: camera.previewLayer, showROIOverlay: false)
                        .frame(height: 230)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "camera.viewfinder")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("背面カメラが利用できない環境でも、既存写真選択や手動寸法入力で計測計算を行えます。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color(.tertiarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            } else if let img = viewModel.capturedImage {
                Picker("編集レイヤー", selection: $editLayer) {
                    ForEach(PlateContourOverlayView.ContourEditLayer.allCases) { layer in
                        Text(layer.rawValue).tag(layer)
                    }
                }
                .pickerStyle(.segmented)

                PlateContourOverlayView(
                    image: img,
                    markerCorners: viewModel.markerCornersNormalized,
                    outerContour: viewModel.outerContourNormalized,
                    holes: viewModel.holesNormalized,
                    endFaceCandidates: viewModel.endFaceResult?.candidates ?? [],
                    editLayer: editLayer,
                    onMoveMarkerCorner: { idx, pt in viewModel.updateMarkerCorner(index: idx, to: pt) },
                    onMoveOuterVertex: { idx, pt in viewModel.updateOuterVertex(index: idx, to: pt) },
                    onMoveHoleVertex: { hIdx, vIdx, pt in viewModel.updateHoleVertex(holeIndex: hIdx, vertexIndex: vIdx, to: pt) }
                )

                Text("緑: 基準マーカー4隅 / 青: 外周輪郭 / 赤: 内部穴（選択レイヤーの頂点をドラッグして補正できます）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    Task {
                        await viewModel.capturePhotoFromCamera()
                        if viewModel.capturedImage != nil { showCameraPreview = false }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if viewModel.isProcessingImage {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "camera.fill")
                        }
                        Text("撮影して解析")
                    }
                    .font(.caption.bold())
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isProcessingImage || camera.permissionState != .authorized)

                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Label("既存写真", systemImage: "photo.on.rectangle")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)

                Button {
                    Task { await viewModel.runOCRLabelRecognition() }
                } label: {
                    if viewModel.isRunningOCR {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("OCR", systemImage: "text.viewfinder")
                            .font(.caption.bold())
                    }
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.capturedImage == nil || viewModel.isRunningOCR)
            }

            if let endFace = viewModel.endFaceResult {
                Text(endFace.warningJa)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Capture Quality Warnings (QTY-04)

    private func captureQualityCard(_ quality: CaptureQualityReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(
                    quality.retakeRecommended ? "撮影品質警告（再撮影を推奨）" : "撮影品質メモ",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption.bold())
                .foregroundStyle(quality.retakeRecommended ? .red : .orange)
                Spacer()
                Text(String(format: "鮮鋭度 %.0f / 白飛び %.1f%%", quality.blurScore, quality.clippedWhiteRatio * 100))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ForEach(quality.warnings) { w in
                Text("• \(w.messageJa)")
                    .font(.caption)
                    .foregroundStyle(.primary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background((quality.retakeRecommended ? Color.red : Color.orange).opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - OCR Label Candidate (QTY-15)

    private func ocrCandidateCard(_ ocr: MaterialLabelOCRCandidate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("OCR ラベル読取候補（未確認・利用者確認後に採用）", systemImage: "text.viewfinder")
                .font(.caption.bold())
                .foregroundStyle(.indigo)
            if let grade = ocr.gradeCandidate {
                Text("規格候補: \(grade) (\(ocr.materialClassCandidate?.displayNameJa ?? "不明"))").font(.caption)
            }
            if let t = ocr.thicknessMMCandidate {
                Text(String(format: "板厚候補: %.1f mm", t)).font(.caption)
            }
            if let num = ocr.materialNumberCandidate {
                Text("材料番号/ロット候補: \(num)").font(.caption)
            }
            Text("原文: \(ocr.rawText.prefix(120))")
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack {
                Button("確認して候補を採用") {
                    viewModel.adoptOCRCandidate()
                }
                .font(.caption.bold())
                .buttonStyle(.borderedProminent)
                Button("破棄", role: .destructive) {
                    viewModel.ocrCandidate = nil
                }
                .font(.caption)
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.indigo.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 3. Plate Marker Calibration & Hole Controls (QTY-02, QTY-03)

    private var plateCalibrationControlsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("3. 寸法基準マーカー校正・穴編集", systemImage: "square.dashed")
                    .font(.subheadline.bold())
                Spacer()
                Text(viewModel.calibrationMethod == .uncalibrated ? "未校正" : "校正済")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(viewModel.calibrationMethod == .uncalibrated ? Color.orange.opacity(0.2) : Color.green.opacity(0.2))
                    .foregroundStyle(viewModel.calibrationMethod == .uncalibrated ? .orange : .green)
                    .clipShape(Capsule())
            }

            HStack {
                Text("基準マーカー1辺 (mm)")
                    .font(.caption)
                Spacer()
                TextField("100", text: $viewModel.markerSizeMMText)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .onChange(of: viewModel.markerSizeMMText) { _, _ in viewModel.recomputeMeasurement() }
            }

            HStack(spacing: 8) {
                Button("マーカー4隅を配置") {
                    viewModel.placeDefaultManualMarkerQuad()
                    editLayer = .marker
                }
                .font(.caption.bold())
                .buttonStyle(.bordered)

                if viewModel.calibrationMethod != .uncalibrated {
                    Button("校正クリア", role: .destructive) {
                        viewModel.clearCalibrationMarker()
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button("+ 穴追加") {
                    viewModel.addEditableHole()
                    editLayer = .holes
                }
                .font(.caption.bold())
                .buttonStyle(.bordered)

                if !viewModel.holesNormalized.isEmpty {
                    Button("- 穴削除", role: .destructive) {
                        viewModel.removeLastHole()
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 4. Material Master, Thickness & Shape-Specific Inputs (QTY-06, QTY-10, QTY-11, QTY-14)

    private var materialAndShapeInputsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("4. 材質・規格・寸法入力", systemImage: "slider.horizontal.3")
                .font(.subheadline.bold())

            if let sourceId = viewModel.sourceIdentifyScanId {
                HStack(spacing: 6) {
                    Image(systemName: "link.circle.fill").foregroundStyle(.green)
                    Text("材質識別結果から引継ぎ済（元Scan ID: \(sourceId.prefix(8))...）")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            if viewModel.selectedShape != .metalScrap {
                HStack {
                    Text("材料マスター")
                        .font(.caption)
                    Spacer()
                    Picker("材料マスター", selection: $viewModel.selectedMasterId) {
                        Text("未選択 / 手動入力").tag("")
                        ForEach(MaterialMasterCatalog.materialEntries) { entry in
                            Text("\(entry.displayNameJa) (\(Int(entry.densityKgPerM3)))").tag(entry.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: viewModel.selectedMasterId) { _, newId in
                        if !newId.isEmpty { viewModel.selectMaterialMaster(id: newId) }
                    }
                }

                labeledInputRow("密度 (kg/m³)", placeholder: "例: 7850", text: $viewModel.densityKgPerM3Text)
            }

            switch viewModel.selectedShape {
            case .steelPlate:
                labeledInputRow("板厚 (mm)", placeholder: "例: 10.0", text: $viewModel.thicknessMMText)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach([3.2, 6.0, 9.0, 10.0, 12.0, 16.0, 19.0, 25.0], id: \.self) { t in
                            Button("\(String(format: "%.1f", t))mm") {
                                viewModel.thicknessMMText = String(format: "%.1f", t)
                                viewModel.recomputeMeasurement()
                            }
                            .font(.caption2)
                            .buttonStyle(.bordered)
                        }
                    }
                }
                labeledInputRow("元材料面積 (m²・任意)", placeholder: "例: 3.0", text: $viewModel.originalAreaM2Text)

            case .sectionSteel:
                HStack {
                    Text("形鋼規格")
                        .font(.caption)
                    Spacer()
                    Picker("規格", selection: $viewModel.selectedSectionStandardId) {
                        ForEach(MaterialMasterCatalog.sectionSteelStandards) { std in
                            Text("\(std.designation) (\(String(format: "%.1f", std.unitWeightKgPerM)) kg/m)").tag(std.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: viewModel.selectedSectionStandardId) { _, _ in viewModel.recomputeMeasurement() }
                }
                labeledInputRow("単位重量 上書き (kg/m・任意)", placeholder: "規格値を使用", text: $viewModel.customUnitWeightText)
                labeledInputRow("1本あたり長さ (m)", placeholder: "例: 6.0", text: $viewModel.pieceLengthMText)
                labeledInputRow("本数", placeholder: "例: 3", text: $viewModel.pieceCountText)
                Toggle("隠れた本数・長さを現物確認済み", isOn: $viewModel.hiddenPiecesConfirmed)
                    .font(.caption)
                    .onChange(of: viewModel.hiddenPiecesConfirmed) { _, _ in viewModel.recomputeMeasurement() }

            case .roundBar:
                labeledInputRow("直径 D (mm)", placeholder: "例: 50", text: $viewModel.outerDiameterMMText)
                labeledInputRow("1本あたり長さ (m)", placeholder: "例: 4.0", text: $viewModel.pieceLengthMText)
                labeledInputRow("本数", placeholder: "例: 5", text: $viewModel.pieceCountText)
                Toggle("隠れた本数・長さを現物確認済み", isOn: $viewModel.hiddenPiecesConfirmed)
                    .font(.caption)
                    .onChange(of: viewModel.hiddenPiecesConfirmed) { _, _ in viewModel.recomputeMeasurement() }

            case .pipe:
                labeledInputRow("外径 D (mm)", placeholder: "例: 100", text: $viewModel.outerDiameterMMText)
                Toggle("肉厚 t から内径 (d = D - 2t) を算出", isOn: $viewModel.pipeUsesWallThickness)
                    .font(.caption)
                    .onChange(of: viewModel.pipeUsesWallThickness) { _, _ in viewModel.recomputeMeasurement() }
                if viewModel.pipeUsesWallThickness {
                    labeledInputRow("肉厚 t (mm)", placeholder: "例: 5.0", text: $viewModel.wallThicknessMMText)
                } else {
                    labeledInputRow("内径 d (mm)", placeholder: "例: 90.0", text: $viewModel.innerDiameterMMText)
                }
                labeledInputRow("1本あたり長さ (m)", placeholder: "例: 3.0", text: $viewModel.pieceLengthMText)
                labeledInputRow("本数", placeholder: "例: 4", text: $viewModel.pieceCountText)
                Toggle("隠れた本数・長さを現物確認済み", isOn: $viewModel.hiddenPiecesConfirmed)
                    .font(.caption)
                    .onChange(of: viewModel.hiddenPiecesConfirmed) { _, _ in viewModel.recomputeMeasurement() }

            case .metalCoil:
                labeledInputRow("コイル外径 (mm)", placeholder: "例: 1200", text: $viewModel.coilOuterDiameterMMText)
                labeledInputRow("巻芯外径 (mm・除外)", placeholder: "例: 508", text: $viewModel.coilCoreDiameterMMText)
                labeledInputRow("コイル幅 (mm)", placeholder: "例: 1000", text: $viewModel.coilWidthMMText)
                labeledInputRow("板厚 (mm・展開長用)", placeholder: "例: 2.0", text: $viewModel.coilThicknessMMText)
                labeledInputRow("充填率 f (0<f≤1)", placeholder: "例: 0.95", text: $viewModel.coilFillFactorText)

            case .metalScrap:
                HStack {
                    Text("かさ密度プリセット")
                        .font(.caption)
                    Spacer()
                    Picker("プリセット", selection: $viewModel.selectedScrapPresetId) {
                        ForEach(MaterialMasterCatalog.scrapBulkDensityPresets) { p in
                            Text("\(p.nameJa) (\(Int(p.minKgPerM3))-\(Int(p.maxKgPerM3)))").tag(p.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: viewModel.selectedScrapPresetId) { _, newId in
                        if let p = MaterialMasterCatalog.scrapBulkDensityPresets.first(where: { $0.id == newId }) {
                            viewModel.scrapDensityMinText = String(format: "%.0f", p.minKgPerM3)
                            viewModel.scrapDensityMaxText = String(format: "%.0f", p.maxKgPerM3)
                            viewModel.recomputeMeasurement()
                        }
                    }
                }
                labeledInputRow("堆積体積 (m³)", placeholder: "例: 2.5", text: $viewModel.scrapVolumeM3Text)
                labeledInputRow("かさ密度 下限 (kg/m³)", placeholder: "1200", text: $viewModel.scrapDensityMinText)
                labeledInputRow("かさ密度 上限 (kg/m³)", placeholder: "2400", text: $viewModel.scrapDensityMaxText)
                TextField("基準面メモ（例: コンクリート床面）", text: $viewModel.scrapReferencePlaneNote)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                TextField("欠測・死角領域メモ", text: $viewModel.scrapOccludedRegionNote)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
            }

            TextField("材料ID / 試料番号（任意）", text: $viewModel.specimenIdInput)
                .textFieldStyle(.roundedBorder)
                .font(.caption)

            Button {
                viewModel.recomputeMeasurement()
            } label: {
                Label("残量を再計算", systemImage: "function")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func labeledInputRow(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        HStack {
            Text(label)
                .font(.caption)
            Spacer()
            TextField(placeholder, text: text)
                .keyboardType(.decimalPad)
                .textFieldStyle(.roundedBorder)
                .frame(width: 120)
                .onChange(of: text.wrappedValue) { _, _ in
                    viewModel.hasUnsavedChanges = true
                }
        }
    }

    // MARK: - 5. Measurement Results Card (QTY-05, QTY-07, QTY-08, AT-12, AT-13)

    private func measurementResultCard(_ rec: RemainingQuantityRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("計測結果（\(rec.shapeType.displayNameJa)）", systemImage: "chart.bar.doc.horizontal")
                    .font(.subheadline.bold())
                Spacer()
                Text(rec.status.displayNameJa)
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(statusColor(rec.status).opacity(0.18))
                    .foregroundStyle(statusColor(rec.status))
                    .clipShape(Capsule())
            }

            Group {
                if let area = rec.areaM2 {
                    resultRow("残存面積（推定）", QuantityCalculator.formatAreaM2(area))
                    if let outer = rec.outerAreaM2, let holes = rec.holesAreaM2, holes > 0 {
                        Text(String(format: "  外周 %.3f m² − 穴 %.3f m²", outer, holes))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if let w = rec.dimensions.boundingWidthMM, let h = rec.dimensions.boundingHeightMM {
                    resultRow("外接寸法（推定）", "\(QuantityCalculator.formatMillimeters(w)) × \(QuantityCalculator.formatMillimeters(h))")
                }
                if let len = rec.totalLengthM {
                    resultRow("総延長", QuantityCalculator.formatMeters(len))
                }
                if let unrolled = rec.unrolledLengthM {
                    resultRow("推定展開長", QuantityCalculator.formatMeters(unrolled))
                }
                if let vol = rec.volumeM3 {
                    resultRow("推定体積", String(format: "%.4f m³", vol))
                }
                if let weight = rec.estimatedWeightKg {
                    resultRow("推定重量（概算）", QuantityCalculator.formatWeightKg(weight), highlighted: true)
                } else if let minW = rec.weightRangeMinKg, let maxW = rec.weightRangeMaxKg {
                    resultRow("推定重量範囲（探索）", "\(QuantityCalculator.formatWeightKg(minW)) 〜 \(QuantityCalculator.formatWeightKg(maxW))", highlighted: true)
                } else {
                    resultRow("推定重量", "未算出（必須入力または基準校正不足）")
                }
                if let ratio = rec.remainingRatioPercent {
                    resultRow("残存率", QuantityCalculator.formatRemainingRatioPercent(ratio))
                }
            }

            if !rec.warnings.isEmpty {
                Divider()
                ForEach(rec.warnings, id: \.self) { warn in
                    Text("• \(warn)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if !rec.inputEvidences.isEmpty {
                DisclosureGroup("入力根拠・出所（\(rec.inputEvidences.count)件）") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(rec.inputEvidences) { ev in
                            Text("• \(ev.field): \(ev.value) \(ev.unit ?? "") [\(ev.sourceType.displayNameJa) / \(ev.confirmed ? "確認済" : "未確認")]")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.caption.bold())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func resultRow(_ title: String, _ value: String, highlighted: Bool = false) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(highlighted ? .title3.bold().monospacedDigit() : .subheadline.bold().monospacedDigit())
                .foregroundStyle(highlighted ? Color.accentColor : .primary)
        }
    }

    private func statusColor(_ status: MeasurementStatus) -> Color {
        switch status {
        case .estimated: return .blue
        case .unconfirmed: return .orange
        case .unmeasurable: return .red
        }
    }

    // MARK: - 6. Ground Truth Registration (QTY-09)

    private var groundTruthCard: some View {
        DisclosureGroup("実測正解値の登録（評価検証用・推定値と別管理）") {
            VStack(spacing: 8) {
                Toggle("実測正解値を記録する", isOn: $viewModel.gtConfirmed)
                    .font(.caption.bold())
                if viewModel.gtConfirmed {
                    labeledInputRow("実測面積 (m²)", placeholder: "任意", text: $viewModel.gtActualAreaM2Text)
                    labeledInputRow("実測重量 (kg)", placeholder: "任意", text: $viewModel.gtActualWeightKgText)
                    labeledInputRow("実測長さ (m)", placeholder: "任意", text: $viewModel.gtActualLengthMText)
                    labeledInputRow("実測本数", placeholder: "任意", text: $viewModel.gtActualCountText)
                    TextField("計測方法（例: CAD面積 / 台秤計量）", text: $viewModel.gtMethodText)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    TextField("使用計測器（例: デジタル台秤 ±0.1kg）", text: $viewModel.gtInstrumentText)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                }
            }
            .padding(.top, 6)
        }
        .font(.subheadline.bold())
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 7. Save & Export JSON / SVG / DXF (COM-08, QTY-12)

    private var saveAndExportCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("保存・エクスポート（JSON / SVG / DXF）", systemImage: "square.and.arrow.up")
                .font(.subheadline.bold())

            HStack(spacing: 8) {
                Button {
                    viewModel.saveCurrentRecordToHistory()
                } label: {
                    Label("履歴へ保存", systemImage: "tray.and.arrow.down.fill")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.currentRecord == nil)

                Button {
                    viewModel.prepareJSONExport()
                } label: {
                    Label("JSON生成", systemImage: "doc.text")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.currentRecord == nil)

                if viewModel.selectedShape == .steelPlate {
                    Button {
                        viewModel.prepareCADExports()
                    } label: {
                        Label("SVG/DXF", systemImage: "square.on.square.dashed")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.currentRecord?.contourGeometry == nil)
                }
            }

            HStack(spacing: 8) {
                if let jsonURL = viewModel.exportedJSONURL {
                    ShareLink(item: jsonURL) {
                        Label("JSON共有", systemImage: "square.and.arrow.up")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
                if let svgURL = viewModel.exportedSVGURL {
                    ShareLink(item: svgURL) {
                        Label("SVG (mm)", systemImage: "square.and.arrow.up")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
                if let dxfURL = viewModel.exportedDXFURL {
                    ShareLink(item: dxfURL) {
                        Label("DXF (mm)", systemImage: "square.and.arrow.up")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var disclaimerBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.shield")
                .foregroundStyle(.secondary)
            Text(MetalScannerConstants.quantityDisclaimerText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
