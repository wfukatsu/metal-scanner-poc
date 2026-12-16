import MetalScannerCore
import SwiftUI

/// Top-level 3-mode container view (Section 8, COM-01, COM-02, COM-04, AT-02).
/// Displays the mode switcher bar at the top and presents ONLY the controls needed by the active mode.
public struct ModeHomeView: View {
    @ObservedObject var viewModel: ScannerAppViewModel

    public init(viewModel: ScannerAppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            modeSwitcherHeader
            Divider()

            Group {
                switch viewModel.modeState.activeMode {
                case .identify:
                    CaptureView(viewModel: viewModel)
                case .measure:
                    RemainingQuantityView(viewModel: viewModel.measureViewModel)
                case .reuse:
                    ReuseAssessmentView(viewModel: viewModel.reuseViewModel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transaction { txn in
                txn.animation = nil
            }
        }
        .navigationTitle("Metal Scanner PoC")
        .navigationBarTitleDisplayMode(.inline)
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
        .sheet(isPresented: $viewModel.showSettings) {
            SettingsView(viewModel: viewModel)
        }
        .alert("未保存の変更があります", isPresented: $viewModel.showDiscardModeSwitchAlert) {
            Button("キャンセル", role: .cancel) {
                viewModel.cancelPendingModeSwitch()
            }
            Button("破棄して切替える", role: .destructive) {
                viewModel.confirmDiscardAndSwitchMode()
            }
        } message: {
            let target = viewModel.modeState.pendingModeSwitch?.displayNameJa ?? ""
            Text("現在のモードに未保存の変更があります。破棄して「\(target)」へ切り替えますか？（外部AI送信同意もリセットされます）")
        }
        .alert(
            "利用不可のモード",
            isPresented: Binding(
                get: { viewModel.unavailableModeAlertMessage != nil },
                set: { if !$0 { viewModel.unavailableModeAlertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                viewModel.unavailableModeAlertMessage = nil
            }
        } message: {
            Text(viewModel.unavailableModeAlertMessage ?? "")
        }
    }

    private var modeSwitcherHeader: some View {
        HStack(spacing: 8) {
            ForEach(ScannerMode.allCases) { mode in
                let isSelected = viewModel.modeState.activeMode == mode
                let availability = viewModel.modeState.availability(for: mode)
                Button {
                    viewModel.requestModeSwitch(to: mode)
                } label: {
                    VStack(spacing: 3) {
                        HStack(spacing: 4) {
                            Image(systemName: mode.systemImage)
                                .font(.caption)
                            Text(mode.displayNameJa)
                                .font(.caption.bold())
                                .lineLimit(1)
                        }
                        switch availability {
                        case .available:
                            Text(mode.priorityLabel)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                        case .experimental(let badge, _):
                            Text(badge)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(isSelected ? .white : .purple)
                        case .unavailable:
                            Text("利用不可")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.orange)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 6)
                    .background(isSelected ? Color.accentColor : Color(.secondarySystemBackground))
                    .foregroundStyle(isSelected ? .white : (availability.isUsable ? .primary : .secondary))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }
}
