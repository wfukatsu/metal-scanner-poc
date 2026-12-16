import MetalScannerCore
import SwiftUI
import UIKit

/// On-device Learning Mode view for collecting labeled metal samples and training
/// the updatable Core ML neural network using iPhone's Apple Neural Engine (NPU).
public struct TrainingModeView: View {
    @ObservedObject var viewModel: ScannerAppViewModel
    @ObservedObject var camera: CameraCaptureService
    @ObservedObject var magnetometer: MagnetometerService
    @ObservedObject var trainer: OnDeviceCoreMLTrainer

    @State private var selectedLabel: MaterialClass = .copper
    @State private var trainingEpochs: Double = 25
    @State private var showClearAllAlert = false
    @State private var showResetModelAlert = false

    public init(viewModel: ScannerAppViewModel) {
        self.viewModel = viewModel
        self.camera = viewModel.cameraService
        self.magnetometer = viewModel.magnetometerService
        self.trainer = viewModel.mlTrainer
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                npuStatusCard

                cameraCaptureCard

                labelAndCaptureControlsCard

                if let feedback = viewModel.trainingFeedbackMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(feedback)
                            .font(.footnote)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.green.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                if let error = viewModel.trainingErrorMessage {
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

                classBalanceCard

                trainingActionCard

                if !trainer.samples.isEmpty {
                    samplesListCard
                }

                technicalNoteCard
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .safeAreaInset(edge: .bottom) {
            bottomTrainingCaptureBar
        }
        .navigationTitle("学習モード（NPU / Core ML）")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await camera.refreshPermissionAndStartIfAuthorized()
        }
        .alert("学習済みモデルをリセットしますか？", isPresented: $showResetModelAlert) {
            Button("キャンセル", role: .cancel) {}
            Button("リセット", role: .destructive) {
                trainer.resetTrainedModel()
                viewModel.trainingFeedbackMessage = "学習済みモデルを初期状態にリセットしました（登録データは保持されます）。"
            }
        } message: {
            Text("端末内の更新済み Core ML モデルを削除します。登録済みの学習データは残るため、いつでも再学習できます。")
        }
        .alert("すべての学習データを削除しますか？", isPresented: $showClearAllAlert) {
            Button("キャンセル", role: .cancel) {}
            Button("すべて削除", role: .destructive) {
                trainer.clearAllSamples()
                viewModel.trainingFeedbackMessage = "すべての学習データと学習済みモデルを削除しました。"
            }
        } message: {
            Text("登録済みの学習サンプル（\(trainer.samples.count)件）と学習済みモデルを完全に削除します。この操作は取り消せません。")
        }
    }

    // MARK: - NPU & Model Status Card

    private var npuStatusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(
                    trainer.isNeuralEngineAvailable
                        ? "Apple Neural Engine (NPU) 有効"
                        : "Core ML (.all) バックエンド",
                    systemImage: trainer.isNeuralEngineAvailable ? "cpu.fill" : "cpu"
                )
                .font(.subheadline.bold())
                .foregroundStyle(trainer.isNeuralEngineAvailable ? .blue : .secondary)

                Spacer()

                Text(trainer.metadata.isTrained ? "学習済" : "未学習")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(trainer.metadata.isTrained ? Color.green.opacity(0.18) : Color.secondary.opacity(0.18))
                    .foregroundStyle(trainer.metadata.isTrained ? .green : .secondary)
                    .clipShape(Capsule())
            }

            Text(trainer.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)

            if trainer.metadata.isTrained {
                HStack(spacing: 12) {
                    if let loss = trainer.metadata.finalLoss {
                        Label(String(format: "Loss %.4f", loss), systemImage: "chart.line.downtrend.xyaxis")
                    }
                    if let ms = trainer.metadata.trainingDurationMs {
                        Label(String(format: "%.0f ms", ms), systemImage: "timer")
                    }
                    Label("\(trainer.metadata.epochs) ep", systemImage: "repeat")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Camera Preview Card

    @ViewBuilder
    private var cameraCaptureCard: some View {
        switch camera.permissionState {
        case .authorized:
            VStack(spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    CameraPreviewView(
                        previewLayer: camera.previewLayer,
                        roi: viewModel.activeROIRect,
                        previewZoomFactor: camera.zoomFactor
                    )
                        .frame(height: 250)

                    HStack(spacing: 8) {
                        Label("学習登録先: \(selectedLabel.displayNameJa)", systemImage: "tag.fill")
                            .font(.caption2.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.72))
                            .foregroundStyle(.cyan)
                            .clipShape(Capsule())

                        if let baseline = magnetometer.baselineMicroTesla {
                            Label(String(format: "磁場基準 %.0fµT", baseline), systemImage: "dot.radiowaves.left.and.right")
                                .font(.caption2.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.72))
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                        }
                    }
                    .padding(10)
                }

                if magnetometer.isAvailable && magnetometer.baselineMicroTesla == nil {
                    Button {
                        Task { await magnetometer.captureBaseline() }
                    } label: {
                        Label("磁気基準値を取得（試料から離して実行・任意）", systemImage: "scope")
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(magnetometer.isSampling)
                }
            }

        case .denied, .restricted:
            VStack(spacing: 8) {
                Image(systemName: "camera.fill.badge.ellipsis")
                    .font(.title2)
                    .foregroundStyle(.orange)
                Text("学習撮影にはカメラ権限が必要です")
                    .font(.subheadline.bold())
                Button("設定アプリを開く") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity)
            .padding()
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12))

        case .unavailable:
            VStack(spacing: 8) {
                Image(systemName: "iphone.slash")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("背面カメラを利用できません（実機で撮影してください）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding()
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12))

        case .notDetermined:
            ProgressView("カメラ権限を確認中...")
                .frame(maxWidth: .infinity)
                .padding()
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    // MARK: - Label Selection & Capture Action

    private var labelAndCaptureControlsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("1. 正解材質を選んで撮影・登録", systemImage: "plus.viewfinder")
                .font(.subheadline.bold())

            Text("材料証明書・XRF等で確認済みの試料を中央ROIに収め、角度や距離を少し変えながら各材質 3〜10 回以上登録すると精度が安定します。")
                .font(.caption2)
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                ForEach(MaterialClass.groundTruthSelectableCases) { material in
                    let isSelected = selectedLabel == material
                    let count = trainer.classCounts[material] ?? 0
                    Button {
                        selectedLabel = material
                    } label: {
                        VStack(spacing: 2) {
                            Text(material.displayNameJa)
                                .font(.caption.bold())
                                .lineLimit(1)
                            Text("\(count) 件")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(isSelected ? .white.opacity(0.9) : .secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)
                        .background(isSelected ? Color.accentColor : Color(.tertiarySystemBackground))
                        .foregroundStyle(isSelected ? .white : .primary)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                TextField("試料ID（任意）", text: $viewModel.specimenIdInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                TextField("表面状態（任意）", text: $viewModel.surfaceConditionInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var bottomTrainingCaptureBar: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                Task {
                    await viewModel.captureTrainingSample(label: selectedLabel)
                }
            } label: {
                HStack(spacing: 8) {
                    if viewModel.isCapturingTrainingSample {
                        ProgressView()
                            .tint(.white)
                        Text("撮影・NPU特徴抽出中...")
                    } else {
                        Image(systemName: "camera.aperture")
                        Text("「\(selectedLabel.displayNameJa)」として撮影・登録")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .disabled(
                viewModel.isCapturingTrainingSample
                || viewModel.isScanning
                || trainer.isTraining
                || camera.permissionState != .authorized
            )
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)
        }
    }

    // MARK: - Dataset Class Balance Card

    private var classBalanceCard: some View {
        let maxCount = max(1, trainer.classCounts.values.max() ?? 1)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("登録データ分布", systemImage: "chart.bar.xaxis")
                    .font(.subheadline.bold())
                Spacer()
                Text("\(trainer.distinctClassCount) クラス / 計 \(trainer.samples.count) 件")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ForEach(MaterialClass.groundTruthSelectableCases) { material in
                let count = trainer.classCounts[material] ?? 0
                HStack(spacing: 8) {
                    Text(material.displayNameJa)
                        .font(.caption)
                        .frame(width: 82, alignment: .leading)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.secondary.opacity(0.15))
                            if count > 0 {
                                Capsule()
                                    .fill(Color.accentColor)
                                    .frame(width: max(8, geo.size.width * CGFloat(count) / CGFloat(maxCount)))
                            }
                        }
                    }
                    .frame(height: 8)
                    Text("\(count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(count > 0 ? .primary : .secondary)
                        .frame(width: 28, alignment: .trailing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - On-Device Training Action Card

    private var trainingActionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("2. オンデバイス学習（Core ML / NPU）", systemImage: "brain")
                .font(.subheadline.bold())

            HStack {
                Text("学習エポック数: \(Int(trainingEpochs))")
                    .font(.caption.monospacedDigit())
                Spacer()
                Text("推奨: 25〜40")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Slider(value: $trainingEpochs, in: 10...60, step: 5)
                .disabled(trainer.isTraining)

            if trainer.isTraining {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(
                        value: Double(trainer.currentEpoch),
                        total: Double(max(1, trainer.totalEpochs))
                    )
                    HStack {
                        Text("Epoch \(trainer.currentEpoch) / \(trainer.totalEpochs)")
                        Spacer()
                        if let loss = trainer.currentLoss {
                            Text(String(format: "Loss: %.4f", loss))
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            Button {
                Task {
                    await viewModel.trainOnDeviceModel(epochs: Int(trainingEpochs))
                }
            } label: {
                HStack {
                    if trainer.isTraining {
                        ProgressView()
                            .tint(.white)
                        Text("オンデバイス学習を実行中...")
                    } else {
                        Image(systemName: "bolt.horizontal.circle.fill")
                        Text(trainer.metadata.isTrained ? "Core ML モデルを再学習" : "Core ML モデルを学習")
                    }
                }
                .font(.subheadline.bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(.indigo)
            .disabled(!trainer.canTrain || viewModel.isCapturingTrainingSample)

            if !trainer.canTrain && !trainer.isTraining {
                Text("※ 学習を開始するには、異なる 2 種類以上の材質をそれぞれ 1 件以上登録してください。")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 10) {
                Button(role: .destructive) {
                    showResetModelAlert = true
                } label: {
                    Label("モデル初期化", systemImage: "arrow.counterclockwise")
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!trainer.metadata.isTrained || trainer.isTraining)

                Button(role: .destructive) {
                    showClearAllAlert = true
                } label: {
                    Label("全データ削除", systemImage: "trash")
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(trainer.samples.isEmpty || trainer.isTraining)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Registered Samples List

    private var samplesListCard: some View {
        DisclosureGroup("登録済み学習サンプル（\(trainer.samples.count) 件）") {
            VStack(spacing: 8) {
                ForEach(trainer.samples.prefix(30)) { sample in
                    HStack(spacing: 10) {
                        sampleThumbnail(base64: sample.ambientThumbnailBase64)
                        sampleThumbnail(base64: sample.flashThumbnailBase64)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(sample.label.displayNameJa)
                                .font(.caption.bold())
                            if let spec = sample.specimenId, !spec.isEmpty {
                                Text("ID: \(spec)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(sample.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            trainer.deleteSample(id: sample.sampleId)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .disabled(trainer.isTraining)
                    }
                    .padding(.vertical, 4)
                    Divider()
                }
                if trainer.samples.count > 30 {
                    Text("直近 30 件を表示中（全 \(trainer.samples.count) 件が学習に使用されます）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 6)
        }
        .font(.subheadline.bold())
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func sampleThumbnail(base64: String) -> some View {
        Group {
            if let data = Data(base64Encoded: base64), let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.2))
                    .frame(width: 36, height: 36)
            }
        }
    }

    // MARK: - Technical Note

    private var technicalNoteCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("NPU / Core ML オンデバイス学習について", systemImage: "info.circle")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text("• 通常光・フラッシュの2枚のROI画像から Vision FeaturePrint (Rev 2) を Apple Neural Engine (NPU) で抽出し、光学・磁気特徴量と結合した1,552次元ベクトルを入力とします。")
            Text("• 学習は端末内の更新可能 Core ML ニューラルネットワーク（MLUpdateTask / computeUnits = .all）で完全オフライン実行され、推論時に NPU を含む最適演算装置で判定します。")
            Text("• 学習データ・モデルは端末内にのみ保存され、外部サーバーへ自動送信されません。本結果は一次推定であり材質証明には使用できません。")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
