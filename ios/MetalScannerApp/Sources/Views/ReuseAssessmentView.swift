import MetalScannerCore
import SwiftUI
import UniformTypeIdentifiers

/// Reuse Assessment Mode UI (Phase 5 / P2, REU-01..REU-07).
public struct ReuseAssessmentView: View {
    @ObservedObject var viewModel: ReuseAssessmentViewModel
    @ObservedObject var historyStore: RecordHistoryStore

    @State private var showCADFileImporter = false

    public init(viewModel: ReuseAssessmentViewModel) {
        self.viewModel = viewModel
        self.historyStore = viewModel.historyStore
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                p2NoticeBanner

                if historyStore.savedRemnantPlates.isEmpty {
                    emptyRemnantsCard
                } else {
                    remnantSelectionCard
                    cadPartInputCard
                    nestingConstraintsCard

                    Button {
                        viewModel.runAssessment()
                    } label: {
                        Label("切出し配置候補を探索", systemImage: "square.grid.3x3.topleft.filled")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)

                    if let err = viewModel.errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.red.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    if let status = viewModel.statusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.green.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    if let assessment = viewModel.currentAssessment,
                       let remnant = viewModel.selectedRemnant {
                        assessmentResultCard(assessment, remnant: remnant)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .fileImporter(
            isPresented: $showCADFileImporter,
            allowedContentTypes: [UTType.svg, UTType.plainText, UTType.data],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let first = urls.first {
                viewModel.importCADFile(from: first)
            }
        }
    }

    private var p2NoticeBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("再利用判定モード（P2 試作）", systemImage: "square.grid.2x2")
                    .font(.subheadline.bold())
                    .foregroundStyle(.purple)
                Spacer()
                Text("P2")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.purple.opacity(0.18))
                    .foregroundStyle(.purple)
                    .clipShape(Capsule())
            }
            Text(MetalScannerConstants.reuseDisclaimerText)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.purple.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var emptyRemnantsCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.dashed")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("保存済みの鋼板・端材データがありません")
                .font(.headline)
            Text("サンプル数値は表示しません。先に「残量計測」モードで鋼板・端材を基準マーカー校正のうえ履歴へ保存してください。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var remnantSelectionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("1. 保存済み端材を選択", systemImage: "tray.full")
                .font(.subheadline.bold())

            Picker("端材レコード", selection: Binding(
                get: { viewModel.selectedRemnant?.measurementId ?? "" },
                set: { viewModel.selectedRemnantId = $0 }
            )) {
                ForEach(historyStore.savedRemnantPlates) { item in
                    let areaTxt = item.areaM2.map { QuantityCalculator.formatAreaM2($0) } ?? "未算出"
                    let matTxt = item.materialClass?.displayNameJa ?? "材質不明"
                    Text("\(matTxt) / \(areaTxt) (\(item.timestamp.formatted(date: .abbreviated, time: .shortened)))")
                        .tag(item.measurementId)
                }
            }
            .pickerStyle(.menu)

            if let rem = viewModel.selectedRemnant {
                VStack(alignment: .leading, spacing: 3) {
                    Text("計測ID: \(rem.measurementId.prefix(12))... / 状態: \(rem.status.displayNameJa)")
                    Text("材質: \(rem.materialClass?.displayNameJa ?? "不明")（\(rem.materialConfirmationStatus.displayNameJa)） / 板厚: \(rem.dimensions.thicknessMM.map { String(format: "%.1f mm", $0) } ?? "未入力")")
                    Text("計測日時: \(rem.timestamp.formatted(date: .numeric, time: .shortened))")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var cadPartInputCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("2. CAD部材形状（DXF / SVG / 矩形）", systemImage: "doc.badge.plus")
                    .font(.subheadline.bold())
                Spacer()
                Button("DXF/SVG読込") {
                    showCADFileImporter = true
                }
                .font(.caption.bold())
                .buttonStyle(.bordered)
            }

            if let imported = viewModel.importedPartContour {
                HStack {
                    Text("読込済: \(imported.name) (\(imported.format.rawValue.uppercased()), \(QuantityCalculator.formatAreaM2(imported.netAreaM2)))")
                        .font(.caption)
                        .foregroundStyle(.blue)
                    Spacer()
                    Button("解除", role: .destructive) {
                        viewModel.clearImportedCAD()
                    }
                    .font(.caption2)
                }
            } else {
                HStack {
                    Text("矩形部材サイズ (mm)")
                        .font(.caption)
                    Spacer()
                    TextField("幅", text: $viewModel.parametricWidthMMText)
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 72)
                    Text("×")
                    TextField("高さ", text: $viewModel.parametricHeightMMText)
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 72)
                }
            }

            TextField("部材名称", text: $viewModel.partNameText)
                .textFieldStyle(.roundedBorder)
                .font(.caption)

            HStack {
                Text("要求材質（任意）")
                    .font(.caption)
                Spacer()
                Picker("要求材質", selection: $viewModel.requiredMaterialClass) {
                    Text("指定なし").tag(Optional<MaterialClass>.none)
                    ForEach(MaterialClass.groundTruthSelectableCases) { mat in
                        Text(mat.displayNameJa).tag(Optional(mat))
                    }
                }
                .pickerStyle(.menu)
            }

            HStack {
                Text("要求板厚 (mm・任意)")
                    .font(.caption)
                Spacer()
                TextField("例: 10.0", text: $viewModel.requiredThicknessMMText)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var nestingConstraintsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("3. 配置制約・計測不確かさ安全余裕", systemImage: "wrench.and.screwdriver")
                .font(.subheadline.bold())

            HStack {
                Text("切断幅 / カーフ (mm)").font(.caption)
                Spacer()
                TextField("3.0", text: $viewModel.kerfWidthMMText)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
            }
            HStack {
                Text("外周・穴余白 (mm)").font(.caption)
                Spacer()
                TextField("5.0", text: $viewModel.edgeMarginMMText)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
            }
            HStack {
                Text("不確かさ安全余裕 (mm)").font(.caption)
                Spacer()
                TextField("5.0", text: $viewModel.safetyMarginMMText)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
            }
            Toggle("90°回転配置を許可", isOn: $viewModel.allow90Rotation)
                .font(.caption)
            Toggle("180°/270°回転配置を許可", isOn: $viewModel.allow180Rotation)
                .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func assessmentResultCard(_ rec: ReuseAssessmentRecord, remnant: RemainingQuantityRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("配置候補結果", systemImage: "checkmark.rectangle.stack")
                    .font(.subheadline.bold())
                Spacer()
                Text(rec.compatibilityStatus.displayNameJa)
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(compatColor(rec.compatibilityStatus).opacity(0.18))
                    .foregroundStyle(compatColor(rec.compatibilityStatus))
                    .clipShape(Capsule())
            }

            if let geo = remnant.contourGeometry {
                NestingPreviewCanvas(geometry: geo, placements: rec.placements)
                    .frame(height: 220)
            }

            HStack {
                VStack(alignment: .leading) {
                    Text("配置候補数（最適解非保証）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("\(rec.candidateCount) 個")
                        .font(.title2.bold().monospacedDigit())
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("推定利用率")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.1f%%", rec.utilizationPercent))
                        .font(.title2.bold().monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                }
            }

            ForEach(rec.compatibilityNotes, id: \.self) { note in
                Text("• \(note)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(rec.unplacedReasons, id: \.self) { reason in
                Text("• 未配置理由: \(reason)")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Divider()

            TextField("確認メモ（加工条件・現物確認事項など）", text: $viewModel.userNoteText)
                .textFieldStyle(.roundedBorder)
                .font(.caption)

            HStack(spacing: 8) {
                Button("候補採用として保存") {
                    viewModel.recordDecision(.accepted)
                }
                .font(.caption.bold())
                .buttonStyle(.borderedProminent)
                .disabled(rec.candidateCount == 0)

                Button("見送り保存", role: .destructive) {
                    viewModel.recordDecision(.rejected)
                }
                .font(.caption)
                .buttonStyle(.bordered)

                Button("JSON生成") {
                    viewModel.prepareJSONExport()
                }
                .font(.caption)
                .buttonStyle(.bordered)
            }

            if let url = viewModel.exportedJSONURL {
                ShareLink(item: url) {
                    Label("再利用判定JSONを共有", systemImage: "square.and.arrow.up")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func compatColor(_ status: ReuseCompatibilityStatus) -> Color {
        switch status {
        case .compatible: return .green
        case .requiresUserConfirmation: return .orange
        case .incompatible: return .red
        }
    }
}

private struct NestingPreviewCanvas: View {
    let geometry: ContourGeometryMM
    let placements: [PartPlacementCandidate]

    var body: some View {
        Canvas { ctx, size in
            let outer = Polygon2D(points: geometry.outerContour)
            let bb = outer.boundingBox()
            let pad: CGFloat = 14
            let scaleX = (size.width - pad * 2) / max(1.0, bb.width)
            let scaleY = (size.height - pad * 2) / max(1.0, bb.height)
            let scale = min(scaleX, scaleY)

            func map(_ p: Point2D) -> CGPoint {
                CGPoint(
                    x: pad + (p.x - bb.minX) * scale,
                    y: pad + (p.y - bb.minY) * scale
                )
            }

            func polyPath(_ pts: [Point2D]) -> Path {
                var path = Path()
                guard let first = pts.first else { return path }
                path.move(to: map(first))
                for p in pts.dropFirst() { path.addLine(to: map(p)) }
                path.closeSubpath()
                return path
            }

            // Remnant outer plate
            let outerPath = polyPath(outer.points)
            ctx.fill(outerPath, with: .color(.gray.opacity(0.22)))
            ctx.stroke(outerPath, with: .color(.primary), lineWidth: 2)

            // Holes
            for h in geometry.holes {
                let hp = polyPath(h)
                ctx.fill(hp, with: .color(.red.opacity(0.25)))
                ctx.stroke(hp, with: .color(.red), lineWidth: 1.5)
            }

            // Placed candidate parts
            for pl in placements {
                let pp = polyPath(pl.placedOuterPolygonMM.points)
                ctx.fill(pp, with: .color(.green.opacity(0.32)))
                ctx.stroke(pp, with: .color(.green), lineWidth: 1.8)
                let center = map(pl.placedOuterPolygonMM.centroid())
                ctx.draw(Text("#\(pl.index)").font(.caption2.bold()), at: center)
            }
        }
        .background(Color(.tertiarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
