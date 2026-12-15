import MetalScannerCore
import SwiftUI

public struct SettingsView: View {
    @ObservedObject var viewModel: ScannerAppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var baseURLString: String = ""
    @State private var authToken: String = ""
    @State private var allowInsecureLocalhost: Bool = true
    @State private var statusMessage: String? = nil

    public init(viewModel: ScannerAppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationStack {
            Form {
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
