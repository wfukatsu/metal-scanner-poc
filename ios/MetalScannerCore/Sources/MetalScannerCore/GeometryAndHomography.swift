import Foundation

// MARK: - 2D Polygon Geometry (Pure SI / mm Geometry Module)

public struct BoundingBox2D: Codable, Equatable, Sendable {
    public let minX: Double
    public let minY: Double
    public let maxX: Double
    public let maxY: Double

    public var width: Double { max(0.0, maxX - minX) }
    public var height: Double { max(0.0, maxY - minY) }

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }

    public func intersects(_ other: BoundingBox2D, tolerance: Double = 0.0) -> Bool {
        !(maxX + tolerance < other.minX ||
          other.maxX + tolerance < minX ||
          maxY + tolerance < other.minY ||
          other.maxY + tolerance < minY)
    }
}

public struct Polygon2D: Codable, Equatable, Sendable {
    public let points: [Point2D]

    public init(points: [Point2D]) {
        // Remove duplicate closing point if identical to first point
        if points.count >= 2,
           let first = points.first,
           let last = points.last,
           abs(first.x - last.x) < 1e-9 && abs(first.y - last.y) < 1e-9 {
            self.points = Array(points.dropLast())
        } else {
            self.points = points
        }
    }

    public var isValidPolygon: Bool {
        points.count >= 3 && area() > 1e-9
    }

    /// Signed area via Shoelace formula (> 0 for counter-clockwise, < 0 for clockwise).
    public func signedArea() -> Double {
        guard points.count >= 3 else { return 0.0 }
        var sum = 0.0
        for i in 0..<points.count {
            let p1 = points[i]
            let p2 = points[(i + 1) % points.count]
            sum += (p1.x * p2.y) - (p2.x * p1.y)
        }
        return 0.5 * sum
    }

    public func area() -> Double {
        abs(signedArea())
    }

    public func perimeter() -> Double {
        guard points.count >= 2 else { return 0.0 }
        var total = 0.0
        for i in 0..<points.count {
            let p1 = points[i]
            let p2 = points[(i + 1) % points.count]
            total += hypot(p2.x - p1.x, p2.y - p1.y)
        }
        return total
    }

    public func boundingBox() -> BoundingBox2D {
        guard let first = points.first else {
            return BoundingBox2D(minX: 0, minY: 0, maxX: 0, maxY: 0)
        }
        var minX = first.x, maxX = first.x
        var minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        return BoundingBox2D(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }

    public func centroid() -> Point2D {
        guard !points.isEmpty else { return Point2D(x: 0, y: 0) }
        let signed = signedArea()
        if abs(signed) < 1e-9 {
            let cx = points.map(\.x).reduce(0, +) / Double(points.count)
            let cy = points.map(\.y).reduce(0, +) / Double(points.count)
            return Point2D(x: cx, y: cy)
        }
        var cx = 0.0
        var cy = 0.0
        for i in 0..<points.count {
            let p1 = points[i]
            let p2 = points[(i + 1) % points.count]
            let cross = p1.x * p2.y - p2.x * p1.y
            cx += (p1.x + p2.x) * cross
            cy += (p1.y + p2.y) * cross
        }
        let factor = 1.0 / (6.0 * signed)
        return Point2D(x: cx * factor, y: cy * factor)
    }

    /// Returns a polygon normalized to counter-clockwise winding.
    public func normalizedCCW() -> Polygon2D {
        signedArea() < 0 ? Polygon2D(points: points.reversed()) : self
    }

    /// Returns a polygon translated so its bounding box min corner sits at (0, 0).
    public func normalizedToOrigin() -> Polygon2D {
        let bb = boundingBox()
        return translated(dx: -bb.minX, dy: -bb.minY)
    }

    public func translated(dx: Double, dy: Double) -> Polygon2D {
        Polygon2D(points: points.map { Point2D(x: $0.x + dx, y: $0.y + dy) })
    }

    public func rotated(degrees: Double, around origin: Point2D = Point2D(x: 0, y: 0)) -> Polygon2D {
        let rad = degrees * .pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        return Polygon2D(points: points.map { p in
            let rx = p.x - origin.x
            let ry = p.y - origin.y
            return Point2D(
                x: origin.x + rx * c - ry * s,
                y: origin.y + rx * s + ry * c
            )
        })
    }

    /// Ray-casting point-in-polygon check (inclusive of boundary within epsilon).
    public func contains(_ point: Point2D, epsilon: Double = 1e-6) -> Bool {
        guard points.count >= 3 else { return false }
        if distanceToBoundary(from: point) <= epsilon {
            return true
        }
        var inside = false
        var j = points.count - 1
        for i in 0..<points.count {
            let pi = points[i]
            let pj = points[j]
            let intersectsY = (pi.y > point.y) != (pj.y > point.y)
            if intersectsY {
                let xIntersect = (pj.x - pi.x) * (point.y - pi.y) / (pj.y - pi.y) + pi.x
                if point.x < xIntersect {
                    inside.toggle()
                }
            }
            j = i
        }
        return inside
    }

    public func edges() -> [(Point2D, Point2D)] {
        guard points.count >= 2 else { return [] }
        return (0..<points.count).map { i in
            (points[i], points[(i + 1) % points.count])
        }
    }

    public func hasSelfIntersection() -> Bool {
        let segs = edges()
        let n = segs.count
        guard n >= 4 else { return false }
        for i in 0..<n {
            for j in (i + 1)..<n {
                // Skip adjacent edges (including wrap-around first/last)
                if j == i + 1 || (i == 0 && j == n - 1) {
                    continue
                }
                if Geometry2D.segmentsIntersect(segs[i].0, segs[i].1, segs[j].0, segs[j].1, inclusive: true) {
                    return true
                }
            }
        }
        return false
    }

    /// Minimum Euclidean distance from a point to any edge of this polygon.
    public func distanceToBoundary(from point: Point2D) -> Double {
        var minDist = Double.greatestFiniteMagnitude
        for (a, b) in edges() {
            let d = Geometry2D.distancePointToSegment(point, a, b)
            if d < minDist { minDist = d }
        }
        return minDist
    }

    /// Minimum distance between edges of two polygons (0 if edges intersect).
    public func minimumEdgeDistance(to other: Polygon2D) -> Double {
        var minDist = Double.greatestFiniteMagnitude
        let e1 = edges()
        let e2 = other.edges()
        for (a1, a2) in e1 {
            for (b1, b2) in e2 {
                if Geometry2D.segmentsIntersect(a1, a2, b1, b2, inclusive: true) {
                    return 0.0
                }
                let d = Geometry2D.distanceBetweenSegments(a1, a2, b1, b2)
                if d < minDist { minDist = d }
            }
        }
        return minDist
    }

    /// Returns true if `other` is strictly contained within `self` with at least `clearance` distance from boundary.
    public func strictlyContains(_ other: Polygon2D, clearance: Double = 0.0) -> Bool {
        guard isValidPolygon && other.isValidPolygon else { return false }
        let bbSelf = boundingBox()
        let bbOther = other.boundingBox()
        if bbOther.minX < bbSelf.minX + clearance - 1e-6 ||
           bbOther.maxX > bbSelf.maxX - clearance + 1e-6 ||
           bbOther.minY < bbSelf.minY + clearance - 1e-6 ||
           bbOther.maxY > bbSelf.maxY - clearance + 1e-6 {
            return false
        }

        // Check every vertex and edge midpoint of `other` is inside `self`
        for (a, b) in other.edges() {
            if !contains(a) { return false }
            let mid = Point2D(x: 0.5 * (a.x + b.x), y: 0.5 * (a.y + b.y))
            if !contains(mid) { return false }
        }

        // Ensure no edge of `other` crosses an edge of `self`
        let e1 = edges()
        let e2 = other.edges()
        for (a1, a2) in e1 {
            for (b1, b2) in e2 {
                if Geometry2D.segmentsIntersect(a1, a2, b1, b2, inclusive: clearance > 1e-6) {
                    return false
                }
            }
        }

        // Ensure minimum clearance from outer boundary
        if clearance > 1e-6 {
            if minimumEdgeDistance(to: other) + 1e-6 < clearance {
                return false
            }
        }
        return true
    }

    /// Returns true if two polygons overlap or come closer than `minClearance`.
    public func overlapsOrViolatesClearance(with other: Polygon2D, minClearance: Double = 0.0) -> Bool {
        let bb1 = boundingBox()
        let bb2 = other.boundingBox()
        guard bb1.intersects(bb2, tolerance: minClearance + 1e-6) else {
            return false
        }

        // Any vertex or centroid inside the other polygon indicates overlap
        if points.contains(where: { other.contains($0) }) ||
           other.points.contains(where: { self.contains($0) }) ||
           other.contains(centroid()) ||
           contains(other.centroid()) {
            return true
        }

        // Edge crossing or clearance violation
        let dist = minimumEdgeDistance(to: other)
        if minClearance > 1e-6 {
            return dist + 1e-6 < minClearance
        }
        return dist <= 1e-7
    }

    /// Ramer-Douglas-Peucker simplification for closed polygon rings.
    public func simplified(epsilon: Double) -> Polygon2D {
        guard points.count > 4, epsilon > 0 else { return self }
        var closed = points
        closed.append(points[0])
        let reduced = Geometry2D.rdp(closed, epsilon: epsilon)
        let ring = Array(reduced.dropLast())
        return ring.count >= 3 ? Polygon2D(points: ring) : self
    }

    public static func rectangle(x: Double = 0, y: Double = 0, width: Double, height: Double) -> Polygon2D {
        Polygon2D(points: [
            Point2D(x: x, y: y),
            Point2D(x: x + width, y: y),
            Point2D(x: x + width, y: y + height),
            Point2D(x: x, y: y + height)
        ])
    }

    public static func circleApproximation(center: Point2D, radius: Double, segments: Int = 24) -> Polygon2D {
        let n = max(8, segments)
        let pts = (0..<n).map { i -> Point2D in
            let theta = 2.0 * .pi * Double(i) / Double(n)
            return Point2D(x: center.x + radius * cos(theta), y: center.y + radius * sin(theta))
        }
        return Polygon2D(points: pts)
    }
}

public enum Geometry2D {
    public static func distance(_ a: Point2D, _ b: Point2D) -> Double {
        hypot(b.x - a.x, b.y - a.y)
    }

    public static func distancePointToSegment(_ p: Point2D, _ a: Point2D, _ b: Point2D) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq < 1e-12 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0.0, min(1.0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let projX = a.x + t * dx
        let projY = a.y + t * dy
        return hypot(p.x - projX, p.y - projY)
    }

    public static func distanceBetweenSegments(_ a1: Point2D, _ a2: Point2D, _ b1: Point2D, _ b2: Point2D) -> Double {
        if segmentsIntersect(a1, a2, b1, b2, inclusive: true) {
            return 0.0
        }
        return min(
            min(distancePointToSegment(a1, b1, b2), distancePointToSegment(a2, b1, b2)),
            min(distancePointToSegment(b1, a1, a2), distancePointToSegment(b2, a1, a2))
        )
    }

    public static func segmentsIntersect(
        _ a1: Point2D,
        _ a2: Point2D,
        _ b1: Point2D,
        _ b2: Point2D,
        inclusive: Bool = true
    ) -> Bool {
        let eps = 1e-9
        let d1 = cross(b1, b2, a1)
        let d2 = cross(b1, b2, a2)
        let d3 = cross(a1, a2, b1)
        let d4 = cross(a1, a2, b2)

        if ((d1 > eps && d2 < -eps) || (d1 < -eps && d2 > eps)) &&
           ((d3 > eps && d4 < -eps) || (d3 < -eps && d4 > eps)) {
            return true
        }

        if inclusive {
            if abs(d1) <= eps && onSegment(b1, b2, a1) { return true }
            if abs(d2) <= eps && onSegment(b1, b2, a2) { return true }
            if abs(d3) <= eps && onSegment(a1, a2, b1) { return true }
            if abs(d4) <= eps && onSegment(a1, a2, b2) { return true }
        }
        return false
    }

    private static func cross(_ a: Point2D, _ b: Point2D, _ c: Point2D) -> Double {
        (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    }

    private static func onSegment(_ a: Point2D, _ b: Point2D, _ p: Point2D) -> Bool {
        let eps = 1e-7
        return p.x >= min(a.x, b.x) - eps && p.x <= max(a.x, b.x) + eps &&
               p.y >= min(a.y, b.y) - eps && p.y <= max(a.y, b.y) + eps
    }

    static func rdp(_ points: [Point2D], epsilon: Double) -> [Point2D] {
        guard points.count >= 3 else { return points }
        var maxDist = 0.0
        var maxIdx = 0
        let first = points.first!
        let last = points.last!
        for i in 1..<(points.count - 1) {
            let d = distancePointToSegment(points[i], first, last)
            if d > maxDist {
                maxDist = d
                maxIdx = i
            }
        }
        if maxDist > epsilon {
            let left = rdp(Array(points[0...maxIdx]), epsilon: epsilon)
            let right = rdp(Array(points[maxIdx..<points.count]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        } else {
            return [first, last]
        }
    }
}

// MARK: - Planar Perspective Homography Calibration (QTY-02, QTY-05, Req 6.2)

public enum HomographyError: Error, Equatable, Sendable {
    case invalidPointCount
    case degenerateConfiguration
    case nonPositiveReferenceSize
}

/// 3x3 planar homography mapping image coordinates (u, v) on the material plane
/// to perspective-corrected real-world millimeter coordinates (X_mm, Y_mm).
public struct PlanarHomography: Codable, Equatable, Sendable {
    /// Row-major 9 elements [h00, h01, h02, h10, h11, h12, h20, h21, h22] with h22 == 1.
    public let matrix: [Double]
    public let meanReprojectionErrorMM: Double
    public let estimatedMMPerUnit: Double
    public let perspectiveSkewRatio: Double

    public init(
        matrix: [Double],
        meanReprojectionErrorMM: Double = 0.0,
        estimatedMMPerUnit: Double = 1.0,
        perspectiveSkewRatio: Double = 1.0
    ) throws {
        guard matrix.count == 9 else {
            throw HomographyError.degenerateConfiguration
        }
        self.matrix = matrix
        self.meanReprojectionErrorMM = meanReprojectionErrorMM
        self.estimatedMMPerUnit = estimatedMMPerUnit
        self.perspectiveSkewRatio = perspectiveSkewRatio
    }

    /// Solves a 3x3 planar homography from 4 ordered corners of a known rectangular reference marker
    /// (top-left, top-right, bottom-right, bottom-left) in image coordinates to real-world mm coordinates.
    public static func fromReferenceRectangle(
        imageCorners: [Point2D],
        widthMM: Double,
        heightMM: Double
    ) throws -> PlanarHomography {
        guard widthMM > 0, heightMM > 0 else {
            throw HomographyError.nonPositiveReferenceSize
        }
        let worldCorners = [
            Point2D(x: 0.0, y: 0.0),
            Point2D(x: widthMM, y: 0.0),
            Point2D(x: widthMM, y: heightMM),
            Point2D(x: 0.0, y: heightMM)
        ]
        return try solve(from: imageCorners, to: worldCorners)
    }

    /// Solves H such that H * [src.x, src.y, 1]^T ~ [dst.x, dst.y, 1]^T using 4 point correspondences.
    public static func solve(from src: [Point2D], to dst: [Point2D]) throws -> PlanarHomography {
        guard src.count == 4 && dst.count == 4 else {
            throw HomographyError.invalidPointCount
        }
        // Check that source quadrilateral is non-degenerate
        let srcPoly = Polygon2D(points: src)
        guard srcPoly.area() > 1e-8 && !srcPoly.hasSelfIntersection() else {
            throw HomographyError.degenerateConfiguration
        }

        // Build 8x8 linear system A * h = b where h = [h00, h01, h02, h10, h11, h12, h20, h21] and h22 = 1.
        var a = Array(repeating: Array(repeating: 0.0, count: 8), count: 8)
        var b = Array(repeating: 0.0, count: 8)

        for i in 0..<4 {
            let x = src[i].x
            let y = src[i].y
            let u = dst[i].x
            let v = dst[i].y

            a[2 * i]     = [x, y, 1, 0, 0, 0, -u * x, -u * y]
            b[2 * i]     = u
            a[2 * i + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y]
            b[2 * i + 1] = v
        }

        guard let solution = solveLinearSystem8x8(a, b) else {
            throw HomographyError.degenerateConfiguration
        }
        let h = solution + [1.0]

        // Compute reprojection error & perspective skew ratio
        var errorSum = 0.0
        for i in 0..<4 {
            guard let projected = applyMatrix(h, to: src[i]) else {
                throw HomographyError.degenerateConfiguration
            }
            errorSum += Geometry2D.distance(projected, dst[i])
        }
        let meanErr = errorSum / 4.0

        let edgeLengths = [
            Geometry2D.distance(src[0], src[1]),
            Geometry2D.distance(src[1], src[2]),
            Geometry2D.distance(src[2], src[3]),
            Geometry2D.distance(src[3], src[0])
        ]
        let dstArea = Polygon2D(points: dst).area()
        let scale = sqrt(dstArea / max(1e-12, srcPoly.area()))
        let minEdge = edgeLengths.min() ?? 1e-9
        let maxEdge = edgeLengths.max() ?? 1.0
        let skewRatio = maxEdge / max(1e-9, minEdge)

        return try PlanarHomography(
            matrix: h,
            meanReprojectionErrorMM: meanErr,
            estimatedMMPerUnit: scale,
            perspectiveSkewRatio: skewRatio
        )
    }

    public func transform(_ point: Point2D) -> Point2D? {
        Self.applyMatrix(matrix, to: point)
    }

    public func transform(_ polygon: Polygon2D) -> Polygon2D? {
        var transformed: [Point2D] = []
        transformed.reserveCapacity(polygon.points.count)
        for p in polygon.points {
            guard let mapped = transform(p) else { return nil }
            transformed.append(mapped)
        }
        return Polygon2D(points: transformed)
    }

    private static func applyMatrix(_ h: [Double], to p: Point2D) -> Point2D? {
        let w = h[6] * p.x + h[7] * p.y + h[8]
        guard abs(w) > 1e-10 else { return nil }
        let x = (h[0] * p.x + h[1] * p.y + h[2]) / w
        let y = (h[3] * p.x + h[4] * p.y + h[5]) / w
        guard x.isFinite && y.isFinite else { return nil }
        return Point2D(x: x, y: y)
    }

    private static func solveLinearSystem8x8(_ matrixA: [[Double]], _ vectorB: [Double]) -> [Double]? {
        let n = 8
        var m = (0..<n).map { i in matrixA[i] + [vectorB[i]] }

        for col in 0..<n {
            // Partial pivoting
            var pivotRow = col
            var maxVal = abs(m[col][col])
            for r in (col + 1)..<n {
                if abs(m[r][col]) > maxVal {
                    maxVal = abs(m[r][col])
                    pivotRow = r
                }
            }
            guard maxVal > 1e-12 else { return nil }
            if pivotRow != col {
                m.swapAt(col, pivotRow)
            }

            let pivot = m[col][col]
            for c in col...n {
                m[col][c] /= pivot
            }

            for r in 0..<n where r != col {
                let factor = m[r][col]
                if abs(factor) > 1e-15 {
                    for c in col...n {
                        m[r][c] -= factor * m[col][c]
                    }
                }
            }
        }

        let x = (0..<n).map { m[$0][n] }
        guard x.allSatisfy(\.isFinite) else { return nil }
        return x
    }
}
