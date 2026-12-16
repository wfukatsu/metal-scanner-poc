import MetalScannerCore
import SwiftUI

/// Guided 4x6 ColorChecker overlay sheet for on-device Finlayson RPCC / 3x3 CCM calibration (Issue #2).
public struct ColorCalibrationGuideView: View {
    @ObservedObject var viewModel: ScannerAppViewModel
    @ObservedObject private var camera: CameraCaptureService
    @ObservedObject private var calibrationService: ColorCalibrationService
    @Environment(\.dismiss) private var dismiss

    @State private var selectedModel: ColorCorrectionModelType = .rootPolynomialDegree2
    @State private var selectedIllumination: IlluminationMode = .torchPulse
    @State private var isCalibrating = false
    @State private var feedbackMessage: String? = nil
    @State private var errorMessage: String? = nil

    /// Normalized 6:4 aspect chart guide rectangle matching ColorChecker Classic / Passport / Nano.
    public static let chartGuideROI = ROIRectNormalized(x: 0.10, y: 0.22, width: 0.80, height: 0.56)

    public init(viewModel: ScannerAppViewModel) {
        self.viewModel = viewModel
        self._camera = ObservedObject(wrappedValue: viewModel.cameraService)
        self._calibrationService = ObservedObject(wrappedValue: viewModel.colorCalibrationService)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    chartPreviewOverlay

                    VStack(alignment: .leading, spacing: 10) {
                        Picker("校正モデル", selection: $selectedModel) {
                            Text("Finlayson 2次 RPCC（推奨）").tag(ColorCorrectionModelType.rootPolynomialDegree2)
                            Text("3×3 線形 CCM").tag(ColorCorrectionModelType.linear3x3)
                        }
                        .pickerStyle(.segmented)

                        Picker("校正時の光源", selection: $selectedIllumination) {
                            ForEach(IlluminationMode.allCases, id: \.self) { mode in
                                Text(mode.displayNameJa).tag(mode)
                            }
                        }

                        TextField("照明環境 ID（例: factory_led_A）", text: $viewModel.lightingEnvIdInput)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .padding(12)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    Button {
                        Task { await runCalibration() }
                    } label: {
                        HStack(spacing: 8) {
                            if isCalibrating {
                                ProgressView().tint(.white)
                                Text("RAW撮影・24パッチ校正中...")
                            } else {
                                Image(systemName: "checkerboard.rectangle")
                                Text("カラーチャート撮影 & 校正実行")
                            }
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isCalibrating || viewModel.isScanning || camera.permissionState != .authorized)

                    if let feedbackMessage {
                        Label(feedbackMessage, systemImage: "checkmark.seal.fill")
                            .font(.footnote)
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.green.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.red.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    if let profile = calibrationService.activeProfile {
                        activeProfileCard(profile)
                    }

                    guideInstructionsCard
                }
                .padding()
            }
            .navigationTitle("ColorChecker 校正")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
            .onAppear {
                selectedIllumination = camera.preferredIlluminationMode
            }
        }
    }

    private var chartPreviewOverlay: some View {
        ZStack {
            CameraPreviewView(previewLayer: camera.previewLayer, showROIOverlay: false)
                .frame(height: 260)

            GeometryReader { geo in
                let roi = Self.chartGuideROI
                let rect = CGRect(
                    x: geo.size.width * roi.x,
                    y: geo.size.height * roi.y,
                    width: geo.size.width * roi.width,
                    height: geo.size.height * roi.height
                )

                ColorCheckerGridOverlay(rect: rect)
                    .allowsHitTesting(false)
            }
            .frame(height: 260)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func activeProfileCard(_ profile: ColorCalibrationProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("適用中の校正プロファイル", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(.green)
                Spacer()
                Text(profile.modelType == .rootPolynomialDegree2 ? "2次 RPCC" : "3×3 CCM")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.15))
                    .clipShape(Capsule())
            }

            HStack {
                metricTile(
                    title: "LOO 平均 ΔE00",
                    value: String(format: "%.2f", profile.looMeanDeltaE00),
                    ok: profile.looMeanDeltaE00 < 2.0
                )
                metricTile(
                    title: "LOO P95 ΔE00",
                    value: String(format: "%.2f", profile.looP95DeltaE00),
                    ok: profile.looP95DeltaE00 < 4.5
                )
                metricTile(
                    title: "グレー線形性 R²",
                    value: String(format: "%.4f", profile.grayLinearityR2),
                    ok: profile.grayLinearityR2 >= 0.995
                )
            }

            HStack {
                Text("ID: \(profile.profileId) / 光源: \(profile.illuminationMode.displayNameJa)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("リセット", role: .destructive) {
                    calibrationService.clearProfile()
                    feedbackMessage = nil
                }
                .font(.caption)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func metricTile(title: String, value: String, ok: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(ok ? .green : .orange)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(.tertiarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var guideInstructionsCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("撮影のコツ", systemImage: "lightbulb")
                .font(.caption.bold())
            Text("• 左上マスに #1 (Dark Skin)、左下マスに #19 (White 9.5) が来る向きで枠に合わせてください。")
            Text("• 正反射の白飛びを防ぐため、チャートに対して約 15°〜30° 傾けて撮影してください。")
            Text("• 目標精度目安: LOO 平均 ΔE00 < 2.0、グレー線形性 R² > 0.999。")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func runCalibration() async {
        isCalibrating = true
        errorMessage = nil
        feedbackMessage = nil
        defer { isCalibrating = false }

        do {
            let profile = try await viewModel.captureAndCalibrateColorChecker(
                chartROI: Self.chartGuideROI,
                modelType: selectedModel,
                illuminationMode: selectedIllumination
            )
            feedbackMessage = String(
                format: "校正完了: LOO 平均 ΔE00 = %.2f（グレー R² = %.4f）",
                profile.looMeanDeltaE00,
                profile.grayLinearityR2
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct ColorCheckerGridOverlay: View {
    let rect: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Outer border
            Path { path in
                path.addRect(rect)
                // 6 columns -> 5 internal vertical lines
                for c in 1..<6 {
                    let x = rect.minX + rect.width * CGFloat(c) / 6.0
                    path.move(to: CGPoint(x: x, y: rect.minY))
                    path.addLine(to: CGPoint(x: x, y: rect.maxY))
                }
                // 4 rows -> 3 internal horizontal lines
                for r in 1..<4 {
                    let y = rect.minY + rect.height * CGFloat(r) / 4.0
                    path.move(to: CGPoint(x: rect.minX, y: y))
                    path.addLine(to: CGPoint(x: rect.maxX, y: y))
                }
            }
            .stroke(Color.yellow.opacity(0.9), lineWidth: 1.5)

            Text("#1 Dark Skin")
                .font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.75))
                .foregroundStyle(.yellow)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .position(x: rect.minX + 36, y: rect.minY - 12)

            Text("#19 White 9.5")
                .font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.75))
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .position(x: rect.minX + 38, y: rect.maxY + 12)
        }
    }
}
