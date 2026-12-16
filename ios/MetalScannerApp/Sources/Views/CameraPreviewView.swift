import AVFoundation
import MetalScannerCore
import SwiftUI
import UIKit

/// Hosts the single shared `AVCaptureVideoPreviewLayer` owned by `CameraCaptureService`
/// with an optional lightweight single-pass central ROI reticle overlay (FR-01).
/// Reparenting an existing `CALayer` avoids AVFoundation main-thread session stalls when switching modes or tabs.
public struct CameraPreviewView: View {
    public let previewLayer: AVCaptureVideoPreviewLayer
    public let roi: ROIRectNormalized
    public let showROIOverlay: Bool

    public init(
        previewLayer: AVCaptureVideoPreviewLayer,
        roi: ROIRectNormalized = .defaultCenter,
        showROIOverlay: Bool = true
    ) {
        self.previewLayer = previewLayer
        self.roi = roi
        self.showROIOverlay = showROIOverlay
    }

    public var body: some View {
        GeometryReader { geometry in
            ZStack {
                SharedPreviewLayerHostView(previewLayer: previewLayer)

                if showROIOverlay {
                    let roiWidth = geometry.size.width * roi.width
                    let roiHeight = geometry.size.height * roi.height
                    let roiSize = min(roiWidth, roiHeight)

                    // Single-pass even-odd cutout mask (no offscreen compositingGroup pass).
                    ROICutoutShape(cutoutSize: roiSize, cornerRadius: 10)
                        .fill(Color.black.opacity(0.35), style: FillStyle(eoFill: true))
                        .allowsHitTesting(false)

                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.yellow, lineWidth: 2.5)
                        .frame(width: roiSize, height: roiSize)
                        .allowsHitTesting(false)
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
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

private struct ROICutoutShape: Shape {
    let cutoutSize: CGFloat
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        let innerRect = CGRect(
            x: rect.midX - cutoutSize / 2,
            y: rect.midY - cutoutSize / 2,
            width: cutoutSize,
            height: cutoutSize
        )
        path.addRoundedRect(in: innerRect, cornerSize: CGSize(width: cornerRadius, height: cornerRadius))
        return path
    }
}

private struct SharedPreviewLayerHostView: UIViewRepresentable {
    let previewLayer: AVCaptureVideoPreviewLayer

    func makeUIView(context: Context) -> PreviewHostContainerView {
        let view = PreviewHostContainerView()
        view.attach(previewLayer: previewLayer)
        return view
    }

    func updateUIView(_ uiView: PreviewHostContainerView, context: Context) {
        if uiView.window != nil {
            uiView.attach(previewLayer: previewLayer)
        }
    }

    static func dismantleUIView(_ uiView: PreviewHostContainerView, coordinator: ()) {
        uiView.detachIfOwned()
    }
}

private final class PreviewHostContainerView: UIView {
    private weak var hostedLayer: AVCaptureVideoPreviewLayer?

    func attach(previewLayer: AVCaptureVideoPreviewLayer) {
        hostedLayer = previewLayer
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if previewLayer.superlayer !== self.layer {
            self.layer.insertSublayer(previewLayer, at: 0)
        }
        if previewLayer.frame != self.bounds && self.bounds.width > 0 && self.bounds.height > 0 {
            previewLayer.frame = self.bounds
        }
        CATransaction.commit()
    }

    func detachIfOwned() {
        if let hosted = hostedLayer, hosted.superlayer === self.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hosted.removeFromSuperlayer()
            CATransaction.commit()
        }
        hostedLayer = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, let hosted = hostedLayer {
            attach(previewLayer: hosted)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let hosted = hostedLayer, window != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if hosted.superlayer !== self.layer {
            self.layer.insertSublayer(hosted, at: 0)
        }
        hosted.frame = self.bounds
        CATransaction.commit()
    }
}
