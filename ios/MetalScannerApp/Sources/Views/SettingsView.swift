import MetalScannerCore
import SwiftUI

public struct SettingsView: View {
    @ObservedObject var viewModel: ScannerAppViewModel
    @ObservedObject private var cameraService: CameraCaptureService
    @ObservedObject private var colorCalibrationService: ColorCalibrationService
    @Environment(\.dismiss) private var dismiss

    @State private var baseURLString: String = ""
    @State private var authToken: String = ""
    @State private var allowInsecureLocalhost: Bool = true
    @State private var statusMessage: String? = nil

    public init(viewModel: ScannerAppViewModel) {
        self.viewModel = viewModel
        self._cameraService = ObservedObject(wrappedValue: viewModel.cameraService)
        self._colorCalibrationService = ObservedObject(wrappedValue: viewModel.colorCalibrationService)
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("光学計測・Bayer RAW・光源設定") {
                    Toggle(
                        "Bayer RAW (DNG) 線形差分を有効化",
                        isOn: $cameraService.preferBayerRAWCapture
                    )
                    HStack {
                        Text("端末の Bayer RAW 対応")
                        Spacer()
                        Text(cameraService.isBayerRAWSupported ? "対応" : "未検出 / JPEGフォールバック")
                            .foregroundStyle(.secondary)
                    }
                    Picker("照射光源モード", selection: $cameraService.preferredIlluminationMode) {
                        ForEach(IlluminationMode.allCases, id: \.self) { mode in
                            Text(mode.displayNameJa).tag(mode)
                        }
                    }
                    TextField("照明環境 ID（例: factory_led_A）", text: $viewModel.lightingEnvIdInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if let profile = colorCalibrationService.activeProfile {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("適用中 ColorChecker 校正: \(profile.profileId)")
                                .font(.subheadline)
                            Text(String(format: "LOO 平均 ΔE00: %.2f / グレー線形性 R²: %.4f", profile.looMeanDeltaE00, profile.grayLinearityR2))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("校正プロファイルをリセット", role: .destructive) {
                            colorCalibrationService.clearProfile()
                        }
                    } else {
                        Text("ColorChecker 校正: 未実施（DNG/線形sRGBベースラインで動作）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        dismiss()
                        viewModel.showCalibrationSheet = true
                    } label: {
                        Label("ColorChecker 校正ガイドを開く", systemImage: "checkerboard.rectangle")
                    }
                }

                Section("外部AIゲートウェイ接続先（任意）") {
                    TextField("https://gateway.example.internal", text: $baseURLString)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    SecureField("Bearer 認証トークン（Keychain保存）", text: $authToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Toggle("ローカル開発用 http://localhost を許可", isOn: $allowInsecureLocalhost)
                }

                Section("セキュリティ・利用上の注意") {
                    Text("• 未設定の場合でも撮影・端末内ルール推定・正解登録・JSON出力はすべてオフラインで動作します。")
                    Text("• OpenAI APIキーはクライアントではなくゲートウェイサーバー側のみで管理してください。")
                    Text("• 認証トークンはiOS Keychainに保存され、ログやJSONエクスポートには出力されません。")
                    Text("• 外部AI利用前に契約・データ保持条件・費用を確認してください。")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let status = statusMessage {
                    Section {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.blue)
                    }
                }
            }
            .navigationTitle("外部AI設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            try viewModel.saveSettings(
                                urlString: baseURLString,
                                token: authToken,
                                allowInsecureLocalhost: allowInsecureLocalhost
                            )
                            dismiss()
                        } catch {
                            statusMessage = "設定の保存に失敗しました: \(error.localizedDescription)"
                        }
                    }
                }
            }
            .onAppear {
                baseURLString = viewModel.gatewaySettings.baseURLString
                allowInsecureLocalhost = viewModel.gatewaySettings.allowInsecureLocalhost
                authToken = viewModel.loadSavedToken()
            }
        }
    }
}
