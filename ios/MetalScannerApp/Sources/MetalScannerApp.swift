import SwiftUI

@main
public struct MetalScannerApp: App {
    @StateObject private var viewModel = ScannerAppViewModel()
    @State private var selectedTab: Int = 0

    public init() {}

    public var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                NavigationStack {
                    ModeHomeView(viewModel: viewModel)
                }
                .tabItem {
                    Label("スキャナー", systemImage: "camera.viewfinder")
                }
                .tag(0)

                NavigationStack {
                    HistoryListView(historyStore: viewModel.historyStore)
                }
                .tabItem {
                    Label("履歴・出力", systemImage: "clock.arrow.circlepath")
                }
                .tag(1)

                NavigationStack {
                    TrainingModeView(viewModel: viewModel)
                }
                .tabItem {
                    Label("学習モード", systemImage: "cpu.fill")
                }
                .tag(2)
            }
            .onChange(of: selectedTab) { _, newTab in
                viewModel.setCaptureScreenVisible(newTab == 0)
            }
        }
    }
}
