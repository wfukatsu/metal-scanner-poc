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
    public let previewZoomFactor: CGFloat
    @State private var isVisible = false

    public init(
        previewLayer: AVCaptureVideoPreviewLayer,
        roi: ROIRectNormalized = .defaultCenter,
        showROIOverlay: Bool = true,
        previewZoomFactor: CGFloat = 1.0
    ) {
        self.previewLayer = previewLayer
        self.roi = roi
        self.showROIOverlay = showROIOverlay
        self.previewZoomFactor = max(1.0, previewZoomFactor)
    }

    public var body: some View {
        GeometryReader { geometry in
            ZStack {
                SharedPreviewLayerHostView(previewLayer: previewLayer, isVisible: isVisible)
                    .scaleEffect(previewZoomFactor)
                    .clipped()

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
        .onAppear {
            isVisible = true
        }
        .onDisappear {
            isVisible = false
        }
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
    let isVisible: Bool

    func makeUIView(context: Context) -> PreviewHostContainerView {
        let view = PreviewHostContainerView()
        view.configure(previewLayer: previewLayer, isVisible: isVisible)
        return view
    }

    func updateUIView(_ uiView: PreviewHostContainerView, context: Context) {
        uiView.configure(previewLayer: previewLayer, isVisible: isVisible)
    }

    static func dismantleUIView(_ uiView: PreviewHostContainerView, coordinator: ()) {
        uiView.releaseOwnership()
    }
}

/// LIFO ownership stack preventing multiple mounted `PreviewHostContainerView`s
/// (e.g., sheets over `CaptureView`, or inactive tabs in `TabView`) from stealing
/// the shared `AVCaptureVideoPreviewLayer` in `layoutSubviews()` and causing an
/// infinite Core Animation layout loop (`0x8BADF00D`).
@MainActor
private final class PreviewLayerOwnershipRegistry {
    static let shared = PreviewLayerOwnershipRegistry()

    private struct WeakHost {
        weak var view: PreviewHostContainerView?
    }

    private var stacks: [ObjectIdentifier: [WeakHost]] = [:]

    func claim(host: PreviewHostContainerView, for previewLayer: AVCaptureVideoPreviewLayer) {
        let key = ObjectIdentifier(previewLayer)
        var stack = (stacks[key] ?? []).filter { $0.view != nil && $0.view !== host }
        stack.append(WeakHost(view: host))
        stacks[key] = stack
        syncAttachment(for: previewLayer)
    }

    func release(host: PreviewHostContainerView, for previewLayer: AVCaptureVideoPreviewLayer) {
        let key = ObjectIdentifier(previewLayer)
        var stack = (stacks[key] ?? []).filter { $0.view != nil && $0.view !== host }
        stacks[key] = stack
        if stack.isEmpty {
            if previewLayer.superlayer === host.layer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                previewLayer.removeFromSuperlayer()
                CATransaction.commit()
            }
        } else {
            syncAttachment(for: previewLayer)
        }
    }

    private func syncAttachment(for previewLayer: AVCaptureVideoPreviewLayer) {
        let key = ObjectIdentifier(previewLayer)
        let alive = (stacks[key] ?? []).compactMap(\.view)
        stacks[key] = alive.map(WeakHost.init)

        guard let target = alive.last(where: { $0.window != nil && $0.isVisibilityClaimed }) else {
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if previewLayer.superlayer !== target.layer {
            target.layer.insertSublayer(previewLayer, at: 0)
        }
        if target.bounds.width > 0 && target.bounds.height > 0 && previewLayer.frame != target.bounds {
            previewLayer.frame = target.bounds
        }
        CATransaction.commit()
    }
}

private final class PreviewHostContainerView: UIView {
    private weak var hostedLayer: AVCaptureVideoPreviewLayer?
    private(set) var isVisibilityClaimed: Bool = false

    func configure(previewLayer: AVCaptureVideoPreviewLayer, isVisible: Bool) {
        let layerChanged = hostedLayer !== previewLayer
        if layerChanged, let previous = hostedLayer {
            PreviewLayerOwnershipRegistry.shared.release(host: self, for: previous)
        }
        hostedLayer = previewLayer

        if isVisible != isVisibilityClaimed || (isVisible && layerChanged) {
            isVisibilityClaimed = isVisible
            if isVisible {
                if window != nil {
                    PreviewLayerOwnershipRegistry.shared.claim(host: self, for: previewLayer)
                }
            } else {
                PreviewLayerOwnershipRegistry.shared.release(host: self, for: previewLayer)
            }
        }
    }

    func releaseOwnership() {
        isVisibilityClaimed = false
        if let hosted = hostedLayer {
            PreviewLayerOwnershipRegistry.shared.release(host: self, for: hosted)
        }
        hostedLayer = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let hosted = hostedLayer else { return }
        if window != nil && isVisibilityClaimed {
            PreviewLayerOwnershipRegistry.shared.claim(host: self, for: hosted)
        } else if window == nil {
            PreviewLayerOwnershipRegistry.shared.release(host: self, for: hosted)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Never reparent `hostedLayer` inside `layoutSubviews()` — only resize if we already own it.
        guard let hosted = hostedLayer, hosted.superlayer === self.layer else { return }
        guard bounds.width > 0, bounds.height > 0, hosted.frame != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hosted.frame = bounds
        CATransaction.commit()
    }
}
