import MetalScannerCore
import SwiftUI
import UIKit

/// Interactive image overlay for reference marker 4 corners (green), outer steel plate contour (blue),
/// internal holes (red), and pipe/bar end-face candidates (orange) (QTY-02, QTY-03, QTY-10, AT-11).
public struct PlateContourOverlayView: View {
    public let image: UIImage
    public let markerCorners: [Point2D]
    public let outerContour: [Point2D]
    public let holes: [[Point2D]]
    public let endFaceCandidates: [EndFaceCandidate]
    public let editLayer: ContourEditLayer
    public let onMoveMarkerCorner: (Int, Point2D) -> Void
    public let onMoveOuterVertex: (Int, Point2D) -> Void
    public let onMoveHoleVertex: (Int, Int, Point2D) -> Void

    public enum ContourEditLayer: String, CaseIterable, Identifiable {
        case marker = "基準マーカー"
        case outer = "外周輪郭"
        case holes = "内部穴"

        public var id: String { rawValue }
    }

    public init(
        image: UIImage,
        markerCorners: [Point2D],
        outerContour: [Point2D],
        holes: [[Point2D]],
        endFaceCandidates: [EndFaceCandidate] = [],
        editLayer: ContourEditLayer,
        onMoveMarkerCorner: @escaping (Int, Point2D) -> Void,
        onMoveOuterVertex: @escaping (Int, Point2D) -> Void,
        onMoveHoleVertex: @escaping (Int, Int, Point2D) -> Void
    ) {
        self.image = image
        self.markerCorners = markerCorners
        self.outerContour = outerContour
        self.holes = holes
        self.endFaceCandidates = endFaceCandidates
        self.editLayer = editLayer
        self.onMoveMarkerCorner = onMoveMarkerCorner
        self.onMoveOuterVertex = onMoveOuterVertex
        self.onMoveHoleVertex = onMoveHoleVertex
    }

    public var body: some View {
        let aspect = max(0.3, image.size.width / max(1.0, image.size.height))
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()

                // Vector overlays
                Canvas { ctx, canvasSize in
                    // Outer contour
                    if outerContour.count >= 3 {
                        let path = makeClosedPath(outerContour, in: canvasSize)
                        ctx.fill(path, with: .color(.blue.opacity(0.18)))
                        ctx.stroke(path, with: .color(.cyan), lineWidth: 2.5)
                    }

                    // Internal holes
                    for hole in holes where hole.count >= 3 {
                        let path = makeClosedPath(hole, in: canvasSize)
                        ctx.fill(path, with: .color(.red.opacity(0.28)))
                        ctx.stroke(path, with: .color(.red), lineWidth: 2.0)
                    }

                    // Reference marker quad
                    if markerCorners.count == 4 {
                        let path = makeClosedPath(markerCorners, in: canvasSize)
                        ctx.fill(path, with: .color(.green.opacity(0.22)))
                        ctx.stroke(path, with: .color(.green), lineWidth: 2.5)
                    }

                    // Pipe / round bar end-face candidates
                    for (idx, cand) in endFaceCandidates.enumerated() {
                        let cx = cand.centerNormalized.x * canvasSize.width
                        let cy = cand.centerNormalized.y * canvasSize.height
                        let r = max(8.0, cand.radiusNormalized * max(canvasSize.width, canvasSize.height))
                        let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                        ctx.stroke(Path(ellipseIn: rect), with: .color(.orange), lineWidth: 2.0)
                        ctx.draw(
                            Text("\(idx + 1)").font(.caption2.bold()).foregroundStyle(.orange),
                            at: CGPoint(x: cx, y: cy)
                        )
                    }
                }
                .allowsHitTesting(false)

                // Draggable handles for currently active edit layer
                switch editLayer {
                case .marker:
                    ForEach(Array(markerCorners.enumerated()), id: \.offset) { idx, pt in
                        draggableHandle(
                            point: pt,
                            color: .green,
                            label: "M\(idx + 1)",
                            in: size
                        ) { updated in
                            onMoveMarkerCorner(idx, updated)
                        }
                    }
                case .outer:
                    ForEach(Array(outerContour.enumerated()), id: \.offset) { idx, pt in
                        draggableHandle(
                            point: pt,
                            color: .cyan,
                            label: "\(idx + 1)",
                            in: size
                        ) { updated in
                            onMoveOuterVertex(idx, updated)
                        }
                    }
                case .holes:
                    ForEach(Array(holes.enumerated()), id: \.offset) { hIdx, hole in
                        ForEach(Array(hole.enumerated()), id: \.offset) { vIdx, pt in
                            draggableHandle(
                                point: pt,
                                color: .red,
                                label: "H\(hIdx + 1)",
                                in: size
                            ) { updated in
                                onMoveHoleVertex(hIdx, vIdx, updated)
                            }
                        }
                    }
                }
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
        )
    }

    private func makeClosedPath(_ points: [Point2D], in size: CGSize) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
        for p in points.dropFirst() {
            path.addLine(to: CGPoint(x: p.x * size.width, y: p.y * size.height))
        }
        path.closeSubpath()
        return path
    }

    private func draggableHandle(
        point: Point2D,
        color: Color,
        label: String,
        in size: CGSize,
        onDrag: @escaping (Point2D) -> Void
    ) -> some View {
        let pos = CGPoint(x: point.x * size.width, y: point.y * size.height)
        return ZStack {
            Circle()
                .fill(color.opacity(0.88))
                .frame(width: 24, height: 24)
            Circle()
                .stroke(Color.white, lineWidth: 2)
                .frame(width: 24, height: 24)
            Text(label)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.black)
        }
        .position(pos)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let nx = min(1.0, max(0.0, value.location.x / max(1.0, size.width)))
                    let ny = min(1.0, max(0.0, value.location.y / max(1.0, size.height)))
                    onDrag(Point2D(x: nx, y: ny))
                }
        )
    }
}
