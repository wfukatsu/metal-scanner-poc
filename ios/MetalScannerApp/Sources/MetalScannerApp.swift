import SwiftUI

@main
public struct MetalScannerApp: App {
    @StateObject private var viewModel = ScannerAppViewModel()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            NavigationStack {
                CaptureView(viewModel: viewModel)
            }
        }
    }
}
