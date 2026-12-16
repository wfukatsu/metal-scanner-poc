import MetalScannerCore
import SwiftUI
import UIKit

public struct ResultComparisonView: View {
    @ObservedObject var viewModel: ScannerAppViewModel
    @State private var selectedGroundTruth: MaterialClass? = nil
    @State private var groundTruthNote: String = ""

    public init(viewModel: ScannerAppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        Group {
            if let scan = viewModel.sessionState.currentScan {
                ScrollView {
                    VStack(spacing: 14) {
                        disclaimerCard

                        scanHeaderCard(scan)

                        roiPreviewCard(scan)

                        if let refined = scan.refinedResult {
                            precisionRefinementCard(refined)
                        }

                        localResultCard(scan)

                        coreMLResultCard(scan)

                        externalAICard(scan)

                        comparisonCard(scan)

                        if scan.features.rawRadiometric != nil || scan.features.multiAngleBRDF != nil {
                            radiometricAndBRDFCard(scan)
                        }

                        featuresCard(scan)

                        groundTruthCard(scan)

                        exportCard(scan)

                        Button(role: .destructive) {
                            viewModel.retakeScan()
                        } label: {
                            Label("再撮影 / 新規スキャン（結果と同意をリセット）", systemImage: "arrow.counterclockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .padding(.top, 4)
                    }
                    .padding()
                }
                .onAppear {
                    selectedGroundTruth = scan.groundTruth.materialClass
                    groundTruthNote = scan.groundTruth.note ?? ""
                }
            } else {
                ContentUnavailableView("スキャン結果がありません", systemImage: "camera")
            }
        }
        .navigationTitle("推定結果・比較")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("閉じる") {
                    viewModel.showResultSheet = false
                }
            }
        }
    }

    private var disclaimerCard: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            Text(MetalScannerConstants.disclaimerText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.orange.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func scanHeaderCard(_ scan: ScanRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Scan ID: \(scan.scanId)")
                .font(.caption.monospaced())
            Text("日時: \(scan.timestamp.formatted(date: .numeric, time: .standard))")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !scan.captureConditions.constraints.isEmpty {
                Divider()
                ForEach(scan.captureConditions.constraints, id: \.self) { item in
                    Text("制約: \(item)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func roiPreviewCard(_ scan: ScanRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("取得した中央ROI画像（2枚）")
                .font(.subheadline.bold())
            HStack(spacing: 12) {
                roiThumbnail(title: "通常光 ROI", base64: scan.images.ambientROIImageBase64)
                roiThumbnail(title: "フラッシュ ROI", base64: scan.images.flashROIImageBase64)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func roiThumbnail(title: String, base64: String) -> some View {
        VStack(spacing: 4) {
            if let data = Data(base64Encoded: base64), let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(height: 110)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Rectangle()
                    .fill(Color.gray.opacity(0.2))
                    .frame(height: 110)
                    .overlay(Text("表示不可").font(.caption))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func precisionRefinementCard(_ refined: PrecisionRefinementResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("フラッシュ高精度スキャン判定", systemImage: "bolt.shield.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(.indigo)
                Spacer()
                Text(String(format: "スコア %.0f%%", refined.score * 100))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(refined.predictedClass == .unknown ? .orange : .indigo)
            }

            HStack {
                Text(refined.predictedClass.displayNameJa)
                    .font(.title2.bold())
                    .foregroundStyle(refined.predictedClass == .unknown ? .orange : .primary)
                Text("(\(refined.predictedClass.rawValue))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                if refined.flashFired {
                    refinementBadge("フラッシュ発光", systemImage: "bolt.fill", color: .orange)
                }
                if refined.usedCoreMLNPU {
                    refinementBadge("NPU 2画像", systemImage: "cpu.fill", color: .blue)
                }
                if refined.usedMagneticField {
                    refinementBadge("磁場差反映", systemImage: "dot.radiowaves.left.and.right", color: .teal)
                }
            }

            if let before = refined.liveEstimateBeforeFlash {
                let deltaPct = Int(((refined.score - before.score) * 100.0).rounded())
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("かざし判定（通常光）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(String(format: "%@ %.0f%%", before.predictedClass.displayNameJa, before.score * 100))
                            .font(.caption.bold().monospacedDigit())
                    }
                    Spacer()
                    Image(systemName: "arrow.right")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("フラッシュ高精度")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Text(String(format: "%@ %.0f%%", refined.predictedClass.displayNameJa, refined.score * 100))
                                .font(.caption.bold().monospacedDigit())
                            if deltaPct != 0 {
                                Text(deltaPct > 0 ? "+\(deltaPct)pt" : "\(deltaPct)pt")
                                    .font(.caption2.bold().monospacedDigit())
                                    .foregroundStyle(deltaPct > 0 ? .green : .orange)
                            }
                        }
                    }
                }
                .padding(8)
                .background(Color(.tertiarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if !refined.topCandidates.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("上位候補スコア（未校正・参考値）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(refined.topCandidates) { cand in
                        HStack(spacing: 8) {
                            Text(cand.materialClass.displayNameJa)
                                .font(.caption2)
                                .frame(width: 78, alignment: .leading)
                            ProgressView(value: min(1.0, max(0.0, cand.score)))
                                .tint(.indigo)
                            Text(String(format: "%.0f%%", cand.score * 100))
                                .font(.caption2.monospacedDigit())
                                .frame(width: 34, alignment: .trailing)
                        }
                    }
                }
            }

            ForEach(refined.refinementNotes, id: \.self) { note in
                Text("• \(note)")
                    .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.indigo.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.indigo.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func refinementBadge(_ title: String, systemImage: String, color: Color) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption2.bold())
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func localResultCard(_ scan: ScanRecord) -> some View {
        let local = scan.localResult
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("端末内ルール推定（オフライン）", systemImage: "cpu")
                    .font(.subheadline.bold())
                Spacer()
                Text(String(format: "%.2f ms", local.inferenceDurationMs))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text(local.predictedClass.displayNameJa)
                    .font(.title3.bold())
                Text("(\(local.predictedClass.rawValue))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            if !local.candidateClasses.isEmpty {
                Text("候補: " + local.candidateClasses.map(\.displayNameJa).joined(separator: " / "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(local.rationale, id: \.self) { line in
                Text("• \(line)")
                    .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func coreMLResultCard(_ scan: ScanRecord) -> some View {
        let ml = scan.coreMLResult ?? .notTrained()
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("オンデバイス Core ML 推定（NPU）", systemImage: "cpu.fill")
                    .font(.subheadline.bold())
                Spacer()
                if let ms = ml.inferenceDurationMs {
                    Text(String(format: "%.1f ms", ms))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            switch ml.status {
            case .notTrained:
                Text("未学習: 「学習モード」タブで2クラス以上のデータを登録して学習すると、NPU によるオンデバイス判定が自動で比較表示されます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .predicted:
                HStack {
                    Text(ml.predictedClass?.displayNameJa ?? "判定不能")
                        .font(.title3.bold())
                        .foregroundStyle(ml.predictedClass == .unknown ? .orange : .primary)
                    if let code = ml.predictedClass?.rawValue {
                        Text("(\(code))")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }

                Text("演算基盤: \(ml.computeBackend) / 学習済 \(ml.trainedClassCount)クラス・\(ml.trainedSampleCount)件")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                let topScores = ml.classScores
                    .compactMap { key, score -> (MaterialClass, Double)? in
                        guard let mat = MaterialClass(rawValue: key), mat != .unknown else { return nil }
                        return (mat, score)
                    }
                    .sorted { $0.1 > $1.1 }
                    .prefix(3)

                if !topScores.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("上位モデル出力スコア（未校正・参考値）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ForEach(Array(topScores), id: \.0.rawValue) { mat, score in
                            HStack(spacing: 8) {
                                Text(mat.displayNameJa)
                                    .font(.caption2)
                                    .frame(width: 78, alignment: .leading)
                                ProgressView(value: min(1.0, max(0.0, score)))
                                Text(String(format: "%.2f", score))
                                    .font(.caption2.monospacedDigit())
                                    .frame(width: 34, alignment: .trailing)
                            }
                        }
                    }
                }

                ForEach(ml.rationale, id: \.self) { line in
                    Text("• \(line)")
                        .font(.caption)
                }

            case .failed:
                Label(ml.errorMessage ?? "Core ML 推論に失敗しました。", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func externalAICard(_ scan: ScanRecord) -> some View {
        let ai = scan.aiResult
        return VStack(alignment: .leading, spacing: 10) {
            Label("外部マルチモーダルAI比較（任意・オプトイン）", systemImage: "sparkles")
                .font(.subheadline.bold())

            if !viewModel.gatewaySettings.isConfigured {
                Text("外部AIゲートウェイURLが未設定です。設定画面からURLと認証トークンを登録すると比較を実行できます（未設定でもオフライン機能は利用可能）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Toggle(isOn: $viewModel.sessionState.externalAIConsentGranted) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("このスキャンの中央ROI画像2枚と特徴量を外部AIへ送信することに同意する")
                            .font(.caption.bold())
                        Text("再撮影時に同意は自動的にリセットされます。機密情報・刻印の写り込みがないことを確認してください。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(viewModel.sessionState.isAnalyzingExternally)

                Button {
                    Task {
                        await viewModel.runExternalAIAnalysis()
                    }
                } label: {
                    HStack {
                        if viewModel.sessionState.isAnalyzingExternally {
                            ProgressView()
                            Text("外部AIへ送信・解析中...")
                        } else {
                            Image(systemName: "paperplane")
                            Text("外部AI推定を実行")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!viewModel.sessionState.externalAIConsentGranted || viewModel.sessionState.isAnalyzingExternally)
            }

            Divider()

            switch ai.status {
            case .notRequested:
                Text("状態: 未実行（同意前は送信されません）")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .succeeded:
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(ai.predictedClass?.displayNameJa ?? "判定不能")
                            .font(.title3.bold())
                        if let code = ai.predictedClass?.rawValue {
                            Text("(\(code))")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let ms = ai.responseDurationMs {
                            Text(String(format: "%.0f ms", ms))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let model = ai.model {
                        Text("モデル: \(model)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let rationale = ai.rationale {
                        Text("根拠: \(rationale)")
                            .font(.caption)
                    }
                    if !ai.observedCues.isEmpty {
                        Text("観測手がかり: " + ai.observedCues.joined(separator: "、"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

            case .refused:
                VStack(alignment: .leading, spacing: 4) {
                    Label("外部AIモデルが判定を拒否しました", systemImage: "hand.raised.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.orange)
                    if let msg = ai.errorMessage ?? ai.rationale {
                        Text(msg)
                            .font(.caption)
                    }
                }

            case .failed:
                VStack(alignment: .leading, spacing: 4) {
                    Label("外部AI推定エラー（\(ai.errorCode?.rawValue ?? "unknown")）", systemImage: "xmark.octagon.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.red)
                    Text(ai.errorMessage ?? "通信または応答処理に失敗しました。")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func comparisonCard(_ scan: ScanRecord) -> some View {
        let comp = scan.comparison
        return VStack(alignment: .leading, spacing: 6) {
            Label("同一スキャン比較結果", systemImage: "arrow.left.arrow.right")
                .font(.subheadline.bold())
            Text(comp.summaryText)
                .font(.body.bold())
                .foregroundStyle(comparisonColor(comp.status))
            HStack {
                Text("ローカル: \(comp.localPredictedClass.displayNameJa)")
                Spacer()
                Text("NPU: \(scan.coreMLResult?.predictedClass?.displayNameJa ?? "未学習")")
                Spacer()
                Text("外部AI: \(comp.aiPredictedClass?.displayNameJa ?? "未取得")")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func comparisonColor(_ status: ComparisonStatus) -> Color {
        switch status {
        case .matched: return .green
        case .mismatched: return .orange
        case .aiRefused: return .orange
        case .aiFailed: return .red
        case .notComparable: return .secondary
        }
    }

    private func radiometricAndBRDFCard(_ scan: ScanRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("RAW 線形差分・CIE Lab・BRDF 実測値", systemImage: "camera.filters")
                    .font(.subheadline.bold())
                Spacer()
                if scan.captureConditions.capturedBayerRAW == true {
                    Text("Bayer RAW")
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.18))
                        .foregroundStyle(.green)
                        .clipShape(Capsule())
                }
            }

            if let raw = scan.features.rawRadiometric {
                HStack(spacing: 8) {
                    telemetryTile(
                        title: "線形フラッシュ ΔY",
                        value: String(format: "%+.4f", raw.linearFlashDelta.deltaLuminance),
                        accent: .primary
                    )
                    telemetryTile(
                        title: "フラッシュ寄与比 η",
                        value: String(format: "%.2f", raw.linearFlashDelta.flashContributionRatio),
                        accent: raw.linearFlashDelta.flashContributionRatio >= 0.35 ? .green : (raw.linearFlashDelta.flashContributionRatio >= 0.15 ? .blue : .orange)
                    )
                    telemetryTile(
                        title: "RAW 飽和率",
                        value: String(format: "%.1f%%", raw.flashLinear.clippedRatio * 100),
                        accent: raw.flashLinear.clippedRatio < 0.25 ? .green : .orange
                    )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("色校正: \(raw.usedColorCheckerCalibration ? "ColorChecker RPCC 適用 (\(raw.calibrationProfileId ?? "-"))" : "未校正（線形sRGB基準）") / 光源: \(raw.linearFlashDelta.illuminationMode.displayNameJa)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let ambLab = raw.ambientLab {
                        Text(String(
                            format: "通常光 Lab: L*=%.1f  a*=%+.1f  b*=%+.1f  C*=%.1f  h=%.1f°",
                            ambLab.medianL, ambLab.medianA, ambLab.medianB, ambLab.medianChroma, ambLab.hueAngleDegrees
                        ))
                    }
                    if let flLab = raw.flashOnlyLab {
                        Text(String(
                            format: "フラッシュ差分 Lab: L*=%.1f  a*=%+.1f  b*=%+.1f  C*=%.1f  h=%.1f°",
                            flLab.medianL, flLab.medianA, flLab.medianB, flLab.medianChroma, flLab.hueAngleDegrees
                        ))
                    }
                }
                .font(.caption.monospacedDigit())

                if let warning = raw.linearFlashDelta.qualityWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            if let brdf = scan.features.multiAngleBRDF, brdf.angleCount >= 2 {
                Divider()
                HStack(spacing: 8) {
                    telemetryTile(
                        title: "鏡面減衰勾配",
                        value: String(format: "%.4f", brdf.specularDecaySlope),
                        accent: .indigo
                    )
                    telemetryTile(
                        title: "角度色度シフト ΔC",
                        value: String(format: "%.1f", brdf.chromaShiftAcrossAngles),
                        accent: brdf.chromaShiftAcrossAngles >= 14.0 ? .orange : .indigo
                    )
                    telemetryTile(
                        title: "異方性スコア",
                        value: String(format: "%.2f", brdf.meanAnisotropyIndex),
                        accent: .indigo
                    )
                }
                Text("複数角度観測: \(brdf.angleCount)角度 / 推奨代表角 \(Int(brdf.recommendedPrimaryAngleDeg))°" + (brdf.azimuthalReflectanceRatio.map { String(format: " / 方位比 %.2f", $0) } ?? ""))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func telemetryTile(title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(.tertiarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func featuresCard(_ scan: ScanRecord) -> some View {
        let f = scan.features
        return DisclosureGroup("観測特徴量（RGB・彩度・輝度・白飛び・フラッシュ差・磁場）") {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(
                    format: "通常光: RGB(%.3f, %.3f, %.3f) / 彩度 %.3f / 輝度 %.3f / 白飛び %.1f%%",
                    f.ambient.rgb.meanR, f.ambient.rgb.meanG, f.ambient.rgb.meanB,
                    f.ambient.meanSaturation, f.ambient.meanLuminance, f.ambient.clippedWhiteRatio * 100
                ))
                Text(String(
                    format: "フラッシュ: RGB(%.3f, %.3f, %.3f) / 彩度 %.3f / 輝度 %.3f / 白飛び %.1f%%",
                    f.flash.rgb.meanR, f.flash.rgb.meanG, f.flash.rgb.meanB,
                    f.flash.meanSaturation, f.flash.meanLuminance, f.flash.clippedWhiteRatio * 100
                ))
                Text(String(
                    format: "フラッシュ画像差: 輝度差 %+.3f / 彩度差 %+.3f",
                    f.flashDelta.luminanceDelta, f.flashDelta.saturationDelta
                ))
                Text("注記: \(f.flashDelta.measurementNote)")
                    .foregroundStyle(.secondary)
                if let delta = f.magneticField.deltaMicroTesla {
                    Text(String(
                        format: "磁場差: %.1f µT（基準 %.1f / 計測 %.1f µT）",
                        delta,
                        f.magneticField.baselineMicroTesla ?? 0,
                        f.magneticField.specimenMicroTesla ?? 0
                    ))
                } else {
                    Text("磁場差: null（\(f.magneticField.status.rawValue)）")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption.monospacedDigit())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
        }
        .font(.subheadline.bold())
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func groundTruthCard(_ scan: ScanRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("正解ラベル登録（推定値とは別管理）", systemImage: "checkmark.seal")
                .font(.subheadline.bold())

            Text("材料証明書・XRF等で確認済みの材質のみ選択してください。未確認の試料は「未確認」のまま記録します。")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Picker("正解材質", selection: $selectedGroundTruth) {
                Text("未確認 (unconfirmed)").tag(Optional<MaterialClass>.none)
                ForEach(MaterialClass.groundTruthSelectableCases) { material in
                    Text("\(material.displayNameJa) (\(material.rawValue))").tag(Optional(material))
                }
            }
            .pickerStyle(.menu)
            .onChange(of: selectedGroundTruth) { _, newValue in
                viewModel.updateGroundTruth(materialClass: newValue, note: groundTruthNote)
            }

            TextField("正解確認方法・メモ（例: ミルシート、SUS304等）", text: $groundTruthNote)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    viewModel.updateGroundTruth(materialClass: selectedGroundTruth, note: groundTruthNote)
                }

            HStack {
                Text("現在の登録状態:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if scan.groundTruth.status == .confirmed, let mat = scan.groundTruth.materialClass {
                    Text("確定: \(mat.displayNameJa)")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                } else {
                    Text("未確認 (unconfirmed)")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                }
            }

            if let confirmedClass = selectedGroundTruth, confirmedClass != .unknown {
                Button {
                    try? viewModel.handoffConfirmedMaterialToMeasure(
                        confirmedClass: confirmedClass,
                        grade: groundTruthNote.isEmpty ? nil : groundTruthNote
                    )
                } label: {
                    Label("確認済み材質（\(confirmedClass.displayNameJa)）を残量計測へ引継ぐ", systemImage: "arrow.right.circle.fill")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)

                Button {
                    Task {
                        await viewModel.addCurrentScanToTrainingDataset(label: confirmedClass)
                    }
                } label: {
                    HStack {
                        if viewModel.isCapturingTrainingSample {
                            ProgressView()
                            Text("NPU特徴抽出・学習データ追加中...")
                        } else if viewModel.addedCurrentScanToTraining {
                            Image(systemName: "checkmark.circle.fill")
                            Text("学習データに追加済み（学習モードで再学習できます）")
                        } else {
                            Image(systemName: "cpu.fill")
                            Text("このスキャンを「\(confirmedClass.displayNameJa)」の学習データに追加")
                        }
                    }
                    .font(.caption.bold())
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isCapturingTrainingSample || viewModel.addedCurrentScanToTraining)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func exportCard(_ scan: ScanRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("JSONデータエクスポート", systemImage: "square.and.arrow.up")
                .font(.subheadline.bold())

            Button {
                viewModel.updateGroundTruth(materialClass: selectedGroundTruth, note: groundTruthNote)
                viewModel.prepareJSONExport()
            } label: {
                Label("スキャンJSONを生成・検証", systemImage: "doc.badge.gearshape")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            if let fileURL = viewModel.exportFileURL {
                ShareLink(item: fileURL) {
                    Label("JSONファイルを共有・保存", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            if let status = viewModel.exportStatusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
