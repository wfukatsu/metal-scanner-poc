import MetalScannerCore
import SwiftUI

/// Guided multi-angle BRDF capture sheet using live CoreMotion gravity tilt feedback (15° / 30° / 45°).
public struct MultiAngleCaptureSheetView: View {
    @ObservedObject var viewModel: ScannerAppViewModel
    @ObservedObject private var camera: CameraCaptureService
    @ObservedObject private var attitude: DeviceAttitudeService
    @Environment(\.dismiss) private var dismiss

    @State private var selectedAngle: StandardCaptureAngle = .deg15
    @State private var selectedAzimuthDeg: Double = 0.0

    public init(viewModel: ScannerAppViewModel) {
        self.viewModel = viewModel
        self._camera = ObservedObject(wrappedValue: viewModel.cameraService)
        self._attitude = ObservedObject(wrappedValue: viewModel.attitudeService)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    ZStack(alignment: .topTrailing) {
                        CameraPreviewView(
                            previewLayer: camera.previewLayer,
                            roi: viewModel.activeROIRect,
                            showROIOverlay: true,
                            previewZoomFactor: camera.zoomFactor
                        )
                            .frame(height: 230)

                        tiltGaugeBadge
                            .padding(10)
                    }

                    angleSelectorCard

                    Button {
                        Task {
                            await viewModel.captureMultiAngleObservation(
                                targetAngle: selectedAngle,
                                azimuthDeg: selectedAzimuthDeg
                            )
                            advanceTargetAngleIfNeeded()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if viewModel.isScanning {
                                ProgressView().tint(.white)
                                Text("RAWペア撮影中...")
                            } else {
                                Image(systemName: "camera.metering.matrix")
                                Text("\(Int(selectedAngle.rawValue))°（方位 \(Int(selectedAzimuthDeg))°）を記録")
                            }
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.isScanning || camera.permissionState != .authorized)

                    if let error = viewModel.captureErrorMessage {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.red.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    if let summary = viewModel.lastMultiAngleSummary, summary.angleCount > 0 {
                        brdfSummaryCard(summary)
                    }

                    if !viewModel.multiAngleObservations.isEmpty {
                        observationsListCard
                    }
                }
                .padding()
            }
            .navigationTitle("複数角度 BRDF 計測")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !viewModel.multiAngleObservations.isEmpty {
                        Button("リセット", role: .destructive) {
                            viewModel.resetMultiAngleSession()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
            .onAppear {
                attitude.startMonitoring()
            }
            .onDisappear {
                attitude.stopMonitoring()
            }
        }
    }

    private var tiltGaugeBadge: some View {
        let aligned = attitude.isAligned(to: selectedAngle, toleranceDeg: 3.0)
        return VStack(alignment: .trailing, spacing: 2) {
            Text(attitude.isAvailable ? String(format: "傾斜 %.1f°", attitude.currentTiltDeg) : "IMU未取得")
                .font(.headline.monospacedDigit())
                .foregroundStyle(aligned ? .green : .yellow)
            Text("目標 \(Int(selectedAngle.rawValue))° ±3°")
                .font(.caption2)
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var angleSelectorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("目標傾斜角（0°正対の白飛びを回避）")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Picker("目標角度", selection: $selectedAngle) {
                ForEach(StandardCaptureAngle.allCases) { angle in
                    Text("\(Int(angle.rawValue))°").tag(angle)
                }
            }
            .pickerStyle(.segmented)

            Picker("方位角（異方性計測用）", selection: $selectedAzimuthDeg) {
                Text("0° 基準").tag(0.0)
                Text("90° 直交").tag(90.0)
            }
            .pickerStyle(.segmented)

            Text(selectedAngle.displayNameJa)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func brdfSummaryCard(_ summary: MultiAngleBRDFSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("BRDF 集計サマリ（\(summary.angleCount)角度）", systemImage: "waveform.path.ecg")
                .font(.subheadline.bold())

            HStack {
                brdfStat("鏡面減衰勾配", String(format: "%.4f", summary.specularDecaySlope))
                brdfStat("角度色度シフト ΔC", String(format: "%.1f", summary.chromaShiftAcrossAngles))
                brdfStat("異方性", String(format: "%.2f", summary.meanAnisotropyIndex))
            }

            if let azRatio = summary.azimuthalReflectanceRatio {
                Text(String(format: "方位 0°/90° 反射比: %.2f（ヘアライン・圧延目評価）", azRatio))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("推奨代表色度角: \(Int(summary.recommendedPrimaryAngleDeg))° — 本画面を閉じて通常スキャンを実行すると BRDF 特徴が自動統合されます。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func brdfStat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(.tertiarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var observationsListCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("記録済み観測")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            ForEach(viewModel.multiAngleObservations) { obs in
                HStack {
                    Text("\(Int(obs.targetAngleDeg))° (実測 \(String(format: "%.1f", obs.measuredTiltDeg))° / 方位\(Int(obs.azimuthDeg))°)")
                        .font(.caption.bold())
                    Spacer()
                    Text(String(format: "ΔY=%.3f η=%.2f", obs.linearFlashDelta.deltaLuminance, obs.linearFlashDelta.flashContributionRatio))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func advanceTargetAngleIfNeeded() {
        let recorded = Set(viewModel.multiAngleObservations.filter { abs($0.azimuthDeg - selectedAzimuthDeg) < 1.0 }.map(\.targetAngleDeg))
        if let next = StandardCaptureAngle.allCases.first(where: { !recorded.contains($0.rawValue) }) {
            selectedAngle = next
        }
    }
}
