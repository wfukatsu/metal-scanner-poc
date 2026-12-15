import AVFoundation
import MetalScannerCore
import SwiftUI
import UIKit

/// Hosts an `AVCaptureVideoPreviewLayer` with a central ROI reticle overlay (FR-01).
public struct CameraPreviewView: View {
    public let session: AVCaptureSession
    public let roi: ROIRectNormalized

    public init(session: AVCaptureSession, roi: ROIRectNormalized = .defaultCenter) {
        self.session = session
        self.roi = roi
    }

    public var body: some View {
        GeometryReader { geometry in
            ZStack {
                CameraPreviewLayerView(session: session)

                // Darkened mask outside central ROI + sharp ROI guide border
                let roiWidth = geometry.size.width * roi.width
                let roiHeight = geometry.size.height * roi.height
                let roiSize = min(roiWidth, roiHeight)

                Rectangle()
                    .fill(Color.black.opacity(0.35))
                    .mask(
                        Rectangle()
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .frame(width: roiSize, height: roiSize)
                                    .blendMode(.destinationOut)
                            )
                            .compositingGroup()
                    )

                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.yellow, lineWidth: 2.5)
                    .frame(width: roiSize, height: roiSize)
                    .overlay(alignment: .top) {
                        Text("中央ROI（試料を配置）")
                            .font(.caption2.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.75))
                            .foregroundStyle(.yellow)
                            .clipShape(Capsule())
                            .offset(y: -26)
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

private struct CameraPreviewLayerView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        uiView.previewLayer.session = session
    }
}

private final class PreviewContainerView: UIView {
    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // swiftlint:disable:next force_cast
        layer as! AVCaptureVideoPreviewLayer
    }
}
