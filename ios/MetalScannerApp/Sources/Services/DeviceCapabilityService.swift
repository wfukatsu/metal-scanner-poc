import Foundation
#if canImport(ARKit)
import ARKit
#endif

/// Detects optional hardware capabilities (LiDAR / ARKit scene reconstruction)
/// so non-Pro iPhone 17 gracefully falls back to marker-based 2D calibration (QTY-13, NFR-09, AT-09).
public struct DeviceCapabilityReport: Equatable, Sendable {
    public let isARKitSupported: Bool
    public let isLiDARSceneReconstructionSupported: Bool
    public let summaryJa: String

    public static func detectCurrentDevice() -> DeviceCapabilityReport {
        #if canImport(ARKit) && !targetEnvironment(simulator)
        let arSupported = ARWorldTrackingConfiguration.isSupported
        let lidarSupported = arSupported && ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
        if lidarSupported {
            return DeviceCapabilityReport(
                isARKitSupported: true,
                isLiDARSceneReconstructionSupported: true,
                summaryJa: "ARKit / LiDAR 深度補助に対応（基準マーカー方式と併用可能）"
            )
        } else if arSupported {
            return DeviceCapabilityReport(
                isARKitSupported: true,
                isLiDARSceneReconstructionSupported: false,
                summaryJa: "LiDAR非搭載端末（基準マーカーによる2D透視校正モードで動作）"
            )
        } else {
            return DeviceCapabilityReport(
                isARKitSupported: false,
                isLiDARSceneReconstructionSupported: false,
                summaryJa: "ARKit非対応環境（基準マーカー方式へフォールバック）"
            )
        }
        #else
        return DeviceCapabilityReport(
            isARKitSupported: false,
            isLiDARSceneReconstructionSupported: false,
            summaryJa: "LiDAR非対応環境（基準マーカーによる2D透視校正モードで動作）"
        )
        #endif
    }
}
