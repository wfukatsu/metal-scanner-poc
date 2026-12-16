import MetalScannerCore
import SwiftUI
import UIKit

public struct CaptureView: View {
    @ObservedObject var viewModel: ScannerAppViewModel
    @ObservedObject var camera: CameraCaptureService
    @ObservedObject var magnetometer: MagnetometerService
    @ObservedObject var trainer: OnDeviceCoreMLTrainer
    @ObservedObject var calibrationService: ColorCalibrationService

    public init(viewModel: ScannerAppViewModel) {
        self.viewModel = viewModel
        self.camera = viewModel.cameraService
        self.magnetometer = viewModel.magnetometerService
        self.trainer = viewModel.mlTrainer
        self.calibrationService = viewModel.colorCalibrationService
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                cameraSection

                if camera.permissionState == .authorized {
                    liveEstimationCard
                }

                if let error = viewModel.captureErrorMessage {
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

                if !camera.lastConstraints.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("撮影条件の制約", systemImage: "info.circle")
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                        ForEach(camera.lastConstraints, id: \.self) { note in
                            Text("• \(note)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.orange.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                magnetometerSection

                radiometricAndMultiAngleSection

                metadataQuickSection

                disclaimerBanner
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .safeAreaInset(edge: .bottom) {
            bottomScanActionBar
        }
        .task {
            await camera.refreshPermissionAndStartIfAuthorized()
        }
        .onAppear {
            viewModel.setCaptureScreenVisible(true)
        }
        .onDisappear {
            viewModel.setCaptureScreenVisible(false)
        }
        .sheet(isPresented: $viewModel.showResultSheet) {
            NavigationStack {
                ResultComparisonView(viewModel: viewModel)
            }
        }
        .sheet(isPresented: $viewModel.showCalibrationSheet) {
            ColorCalibrationGuideView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showMultiAngleSheet) {
            MultiAngleCaptureSheetView(viewModel: viewModel)
        }
    }

    private var bottomScanActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Button {
                    Task {
                        await viewModel.performScan()
                    }
                } label: {
                    HStack(spacing: 8) {
                        if viewModel.isScanning {
                            ProgressView()
                                .tint(.white)
                            Text("通常光・フラッシュ撮影中...")
                        } else {
                            Image(systemName: "bolt.circle.fill")
                            Text("スキャン実行（フラッシュ高精度）")
                        }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isScanning || camera.permissionState != .authorized)

                if viewModel.sessionState.currentScan != nil {
                    Button {
                        viewModel.showResultSheet = true
                    } label: {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.headline)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("直前のスキャン結果を表示")
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)
        }
    }

    private var disclaimerBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.shield")
                .foregroundStyle(.secondary)
            Text(MetalScannerConstants.disclaimerText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var cameraSection: some View {
        switch camera.permissionState {
        case .authorized:
            VStack(spacing: 8) {
                ZStack {
                    CameraPreviewView(
                        previewLayer: camera.previewLayer,
                        roi: viewModel.activeROIRect,
                        previewZoomFactor: camera.zoomFactor
                    )
                        .frame(height: 270)

                VStack {
                    HStack {
                        LiveEstimateBadgeView(
                            liveStore: viewModel.livePreviewStore,
                            isEnabled: viewModel.isLiveDetectionEnabled
                        )
                        Spacer()
                        Text(viewModel.isLiveDetectionEnabled ? (trainer.metadata.isTrained ? "LIVE NPU" : "LIVE 光学") : "LIVE OFF")
                            .font(.caption2.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.65))
                            .foregroundStyle(viewModel.isLiveDetectionEnabled ? .cyan : .gray)
                            .clipShape(Capsule())
                    }
                    .padding(10)

                    Spacer()

                    HStack(spacing: 8) {
                        Label(
                            camera.isFlashSupported ? "フラッシュ対応" : "フラッシュ非対応",
                            systemImage: camera.isFlashSupported ? "bolt.fill" : "bolt.slash"
                        )
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.65))
                        .foregroundStyle(camera.isFlashSupported ? .yellow : .orange)
                        .clipShape(Capsule())

                        Label(
                            trainer.metadata.isTrained ? "NPUモデル稼働中" : "NPU未学習",
                            systemImage: "cpu.fill"
                        )
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.65))
                        .foregroundStyle(trainer.metadata.isTrained ? .cyan : .gray)
                        .clipShape(Capsule())

                        Label(
                            viewModel.gatewaySettings.isConfigured ? "外部AI設定済" : "オフライン",
                            systemImage: viewModel.gatewaySettings.isConfigured ? "network" : "wifi.slash"
                        )
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.65))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())

                        Spacer(minLength: 0)
                    }
                    .padding(10)
                }
                }

                // Compact optical framing controls for small specimens (coins, fasteners) and adaptive Torch readout
                HStack(spacing: 8) {
                    Button {
                        let nextZoom: CGFloat = camera.zoomFactor >= 1.5 ? 1.0 : 2.0
                        viewModel.setCameraZoomFactor(nextZoom)
                    } label: {
                        Label(
                            camera.zoomFactor >= 1.5 ? "ズーム 2×" : "ズーム 1×",
                            systemImage: camera.zoomFactor >= 1.5 ? "minus.magnifyingglass" : "plus.magnifyingglass"
                        )
                        .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                    .tint(camera.zoomFactor >= 1.5 ? .blue : .secondary)

                    Button {
                        viewModel.useSmallSpecimenROI.toggle()
                    } label: {
                        Label(
                            viewModel.useSmallSpecimenROI ? "小物ROI 18%" : "標準ROI 35%",
                            systemImage: viewModel.useSmallSpecimenROI ? "viewfinder.circle.fill" : "viewfinder"
                        )
                        .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                    .tint(viewModel.useSmallSpecimenROI ? .orange : .secondary)

                    Spacer(minLength: 0)

                    if camera.preferredIlluminationMode == .torchPulse {
                        Text(String(format: "Torch 自動(%.0f%%)", camera.lastTorchLevel * 100))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

        case .denied, .restricted:
            VStack(spacing: 12) {
                Image(systemName: "camera.fill.badge.ellipsis")
                    .font(.largeTitle)
                    .foregroundStyle(.orange)
                Text("カメラ権限が許可されていません")
                    .font(.headline)
                Text("試料を中央ROIに配置して撮影するため、iOSの「設定」からカメラへのアクセスを許可してください。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("設定アプリを開く") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 240)
            .padding()
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14))

        case .unavailable:
            VStack(spacing: 10) {
                Image(systemName: "iphone.slash")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("背面カメラを利用できません")
                    .font(.headline)
                Text(camera.setupErrorMessage ?? "iPhone実機で実行してください。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 220)
            .padding()
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14))

        case .notDetermined:
            VStack(spacing: 10) {
                ProgressView()
                Text("カメラ権限を確認しています...")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 220)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    private var liveEstimationCard: some View {
        LiveEstimationCardView(
            liveStore: viewModel.livePreviewStore,
            isEnabled: $viewModel.isLiveDetectionEnabled
        )
    }

    private var magnetometerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("磁気センサー（参考特徴量）", systemImage: "dot.radiowaves.left.and.right")
                    .font(.subheadline.bold())
                Spacer()
                if let baseline = magnetometer.baselineMicroTesla {
                    Text(String(format: "基準 %.1f µT", baseline))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.blue)
                } else {
                    Text("基準未取得")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text(magnetometer.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    Task {
                        await magnetometer.captureBaseline()
                    }
                } label: {
                    Label("基準値を取得（試料から離す）", systemImage: "scope")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .disabled(!magnetometer.isAvailable || magnetometer.isSampling)

                if magnetometer.baselineMicroTesla != nil {
                    Button("リセット", role: .destructive) {
                        magnetometer.resetBaseline()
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

    private var radiometricAndMultiAngleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("RAW 校正・複数角度 BRDF 計測", systemImage: "camera.filters")
                    .font(.subheadline.bold())
                Spacer()
                Text(camera.isBayerRAWSupported ? "Bayer RAW" : "JPEG")
                    .font(.caption2.bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(camera.isBayerRAWSupported ? Color.green.opacity(0.18) : Color.secondary.opacity(0.15))
                    .foregroundStyle(camera.isBayerRAWSupported ? .green : .secondary)
                    .clipShape(Capsule())
            }

            HStack(spacing: 10) {
                Button {
                    viewModel.showCalibrationSheet = true
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("色校正（白紙/チャート）", systemImage: "checkerboard.rectangle")
                            .font(.caption.bold())
                        if let prof = calibrationService.activeProfile {
                            if prof.modelType == .whiteReference1Point {
                                Text("1点白色校正済")
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            } else {
                                Text(String(format: "済 (ΔE00 %.2f)", prof.looMeanDeltaE00))
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            }
                        } else {
                            Text("未校正（任意）")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(camera.permissionState != .authorized)

                Button {
                    viewModel.showMultiAngleSheet = true
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("複数角度 BRDF", systemImage: "angle")
                            .font(.caption.bold())
                        if viewModel.multiAngleObservations.isEmpty {
                            Text("15° / 30° / 45°")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("\(viewModel.multiAngleObservations.count)角度 記録済")
                                .font(.caption2)
                                .foregroundStyle(.blue)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(camera.permissionState != .authorized)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var metadataQuickSection: some View {
        DisclosureGroup("任意の試料メモ（任意・P1連携用）") {
            VStack(spacing: 8) {
                TextField("試料ID（例: CU-001）", text: $viewModel.specimenIdInput)
                    .textFieldStyle(.roundedBorder)
                TextField("表面状態（例: 研磨・酸化・鏡面）", text: $viewModel.surfaceConditionInput)
                    .textFieldStyle(.roundedBorder)
            }
            .padding(.top, 6)
        }
        .font(.subheadline)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// Isolated observer for the live HUD pill so 2Hz inference updates never re-render `ModeHomeView` or `CameraPreviewView`.
private struct LiveEstimateBadgeView: View {
    @ObservedObject var liveStore: LivePreviewStore
    let isEnabled: Bool

    var body: some View {
        if isEnabled, let live = liveStore.estimate {
            HStack(spacing: 6) {
                Circle()
                    .fill(live.predictedClass == .unknown ? Color.orange : Color.green)
                    .frame(width: 8, height: 8)
                Text(live.predictedClass.displayNameJa)
                    .font(.caption.bold())
                Text(String(format: "%.0f%%", live.score * 100))
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(.cyan)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.75))
            .foregroundStyle(.white)
            .clipShape(Capsule())
        }
    }
}

private struct LiveEstimationCardView: View {
    @ObservedObject var liveStore: LivePreviewStore
    @Binding var isEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("かざしリアルタイム判定（通常光）", systemImage: "viewfinder.circle.fill")
                    .font(.subheadline.bold())
                Spacer()
                Toggle("LIVE", isOn: $isEnabled)
                    .labelsHidden()
                    .controlSize(.mini)
            }

            if !isEnabled {
                Text("ライブ判定はオフです。オンにするとカメラをかざすだけで金属種別とスコアをリアルタイム表示します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let live = liveStore.estimate {
                HStack(alignment: .firstTextBaseline) {
                    Text(live.predictedClass.displayNameJa)
                        .font(.title3.bold())
                        .foregroundStyle(live.predictedClass == .unknown ? .orange : .primary)
                    Text("(\(live.predictedClass.rawValue))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(String(format: "スコア %.0f%%", live.score * 100))
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(live.predictedClass == .unknown ? .orange : Color.accentColor)
                        Text(String(format: "%.1f ms", live.inferenceDurationMs))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                ProgressView(value: min(1.0, max(0.0, live.score)))
                    .tint(live.predictedClass == .unknown ? .orange : Color.accentColor)

                if !live.topCandidates.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(live.source.displayNameJa)
                                .font(.caption2.bold())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("※未校正スコア")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(live.topCandidates) { cand in
                            HStack(spacing: 8) {
                                Text(cand.materialClass.displayNameJa)
                                    .font(.caption2)
                                    .frame(width: 78, alignment: .leading)
                                ProgressView(value: min(1.0, max(0.0, cand.score)))
                                Text(String(format: "%.0f%%", cand.score * 100))
                                    .font(.caption2.monospacedDigit())
                                    .frame(width: 34, alignment: .trailing)
                            }
                        }
                    }
                }

                Text(live.hintText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("中央ROIに試料をかざすとリアルタイムで金属種別とスコアを推定します...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
