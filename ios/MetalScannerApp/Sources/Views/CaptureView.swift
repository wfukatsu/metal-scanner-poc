import MetalScannerCore
import SwiftUI
import UIKit

public struct CaptureView: View {
    @ObservedObject var viewModel: ScannerAppViewModel
    @ObservedObject var camera: CameraCaptureService
    @ObservedObject var magnetometer: MagnetometerService

    public init(viewModel: ScannerAppViewModel) {
        self.viewModel = viewModel
        self.camera = viewModel.cameraService
        self.magnetometer = viewModel.magnetometerService
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                disclaimerBanner

                cameraSection

                magnetometerSection

                metadataQuickSection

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

                Button {
                    Task {
                        await viewModel.performScan()
                    }
                } label: {
                    HStack {
                        if viewModel.isScanning {
                            ProgressView()
                                .tint(.white)
                            Text("通常光・フラッシュ連続撮影中...")
                        } else {
                            Image(systemName: "camera.shutter.button")
                            Text("スキャン実行（通常光 + フラッシュ）")
                        }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isScanning || camera.permissionState != .authorized)

                if viewModel.sessionState.currentScan != nil {
                    Button {
                        viewModel.showResultSheet = true
                    } label: {
                        Label("直前のスキャン結果・比較を表示", systemImage: "doc.text.magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding()
        }
        .navigationTitle("Metal Scanner PoC")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    viewModel.showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("外部AI設定")
            }
        }
        .task {
            await camera.refreshPermissionAndStartIfAuthorized()
        }
        .sheet(isPresented: $viewModel.showSettings) {
            SettingsView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showResultSheet) {
            NavigationStack {
                ResultComparisonView(viewModel: viewModel)
            }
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
            ZStack(alignment: .bottomLeading) {
                CameraPreviewView(session: camera.session, roi: .defaultCenter)
                    .frame(height: 320)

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
                        viewModel.gatewaySettings.isConfigured ? "外部AI設定済（同意後送信）" : "オフライン動作",
                        systemImage: viewModel.gatewaySettings.isConfigured ? "network" : "wifi.slash"
                    )
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.65))
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
                }
                .padding(10)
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
