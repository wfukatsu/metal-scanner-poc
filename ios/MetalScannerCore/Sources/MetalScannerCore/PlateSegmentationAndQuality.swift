import Foundation

// MARK: - Capture Quality Analyzer (QTY-04)

public struct CaptureQualityAnalyzer: Sendable {
    public let blurVarianceThreshold: Double
    public let overexposureRatioThreshold: Double
    public let strongReflectionRatioThreshold: Double
    public let underexposureLuminanceThreshold: Double

    public init(
        blurVarianceThreshold: Double = 35.0,
        overexposureRatioThreshold: Double = 0.20,
        strongReflectionRatioThreshold: Double = 0.12,
        underexposureLuminanceThreshold: Double = 0.12
    ) {
        self.blurVarianceThreshold = blurVarianceThreshold
        self.overexposureRatioThreshold = overexposureRatioThreshold
        self.strongReflectionRatioThreshold = strongReflectionRatioThreshold
        self.underexposureLuminanceThreshold = underexposureLuminanceThreshold
    }

    public func analyze(
        buffer: RGBAImageBuffer,
        touchesImageBorder: Bool,
        markerDetected: Bool,
        perspectiveSkewRatio: Double? = nil,
        missingScaleMetadata: Bool = false
    ) -> CaptureQualityReport {
        let w = buffer.width
        let h = buffer.height
        let pixelCount = max(1, w * h)

        var gray = [Double](repeating: 0.0, count: pixelCount)
        var clippedCount = 0
        var lumSum = 0.0
        for i in 0..<pixelCount {
            let idx = i * 4
            let r = Double(buffer.bytes[idx])
            let g = Double(buffer.bytes[idx + 1])
            let b = Double(buffer.bytes[idx + 2])
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            gray[i] = y
            lumSum += y / 255.0
            if buffer.bytes[idx] >= 250 && buffer.bytes[idx + 1] >= 250 && buffer.bytes[idx + 2] >= 250 {
                clippedCount += 1
            }
        }

        let clippedRatio = Double(clippedCount) / Double(pixelCount)
        let meanLum = lumSum / Double(pixelCount)

        // Laplacian variance for blur estimation (4-neighbor kernel)
        var lapSum = 0.0
        var lapSqSum = 0.0
        var lapCount = 0
        if w >= 3 && h >= 3 {
            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let c = gray[y * w + x]
                    let lap = gray[(y - 1) * w + x] + gray[(y + 1) * w + x] +
                              gray[y * w + (x - 1)] + gray[y * w + (x + 1)] - 4.0 * c
                    lapSum += lap
                    lapSqSum += lap * lap
                    lapCount += 1
                }
            }
        }
        let blurVar: Double
        if lapCount > 0 {
            let meanLap = lapSum / Double(lapCount)
            blurVar = max(0.0, (lapSqSum / Double(lapCount)) - (meanLap * meanLap))
        } else {
            blurVar = 0.0
        }

        var warnings: [CaptureQualityWarning] = []
        var retake = false

        if blurVar < blurVarianceThreshold {
            warnings.append(CaptureQualityWarning(
                code: .blurry,
                severity: "retake_recommended",
                messageJa: "画像にぼけが検出されました（鮮鋭度スコア \(String(format: "%.1f", blurVar))）。ピントを合わせて再撮影を推奨します。"
            ))
            retake = true
        }

        if clippedRatio >= overexposureRatioThreshold {
            warnings.append(CaptureQualityWarning(
                code: .overexposed,
                severity: "retake_recommended",
                messageJa: "過露出（白飛び率 \(String(format: "%.1f%%", clippedRatio * 100))）が検出されました。照明角度を変えて再撮影を推奨します。"
            ))
            retake = true
        } else if clippedRatio >= strongReflectionRatioThreshold {
            warnings.append(CaptureQualityWarning(
                code: .strongReflection,
                severity: "warning",
                messageJa: "強い反射領域（\(String(format: "%.1f%%", clippedRatio * 100))）があります。輪郭抽出結果を確認・手動補正してください。"
            ))
        }

        if meanLum < underexposureLuminanceThreshold {
            warnings.append(CaptureQualityWarning(
                code: .underexposed,
                severity: "warning",
                messageJa: "撮影環境が暗く輪郭境界が不鮮明な可能性があります。照明を確保してください。"
            ))
        }

        if touchesImageBorder {
            warnings.append(CaptureQualityWarning(
                code: .outOfFrame,
                severity: "retake_recommended",
                messageJa: "対象が画面端にはみ出している可能性があります。全体が収まる距離で再撮影してください。"
            ))
            retake = true
        }

        if !markerDetected {
            warnings.append(CaptureQualityWarning(
                code: .markerMissing,
                severity: "retake_recommended",
                messageJa: "寸法基準マーカーが自動検出されませんでした。マーカー4隅を手動指定するか、同一平面に配置して再撮影してください。"
            ))
            retake = true
        }

        if let skew = perspectiveSkewRatio, skew > 1.75 {
            warnings.append(CaptureQualityWarning(
                code: .highPerspectiveDistortion,
                severity: "warning",
                messageJa: "撮影角度の傾きが大きいため透視誤差が増える可能性があります（正対撮影推奨）。"
            ))
        }

        if missingScaleMetadata {
            warnings.append(CaptureQualityWarning(
                code: .missingScaleMetadata,
                severity: "warning",
                messageJa: "既存写真にスケール情報が含まれていません。基準マーカー4隅または既知寸法を入力してください。"
            ))
        }

        return CaptureQualityReport(
            blurScore: (blurVar * 100.0).rounded() / 100.0,
            clippedWhiteRatio: (clippedRatio * 10000.0).rounded() / 10000.0,
            meanLuminance: (meanLum * 10000.0).rounded() / 10000.0,
            touchesImageBorder: touchesImageBorder,
            markerDetected: markerDetected,
            retakeRecommended: retake,
            warnings: warnings
        )
    }
}

// MARK: - Plate Segmentation & Reference Marker Detection (QTY-02, QTY-03)

public struct PlateSegmentationResult: Equatable, Sendable {
    /// Outer plate contour in normalized image coordinates (0...1, top-left origin).
    public let outerContourNormalized: Polygon2D?
    /// Internal holes in normalized image coordinates (0...1, top-left origin).
    public let holesNormalized: [Polygon2D]
    /// Detected square reference marker 4 corners in normalized image coordinates (TL, TR, BR, BL).
    public let markerCornersNormalized: [Point2D]?
    public let touchesImageBorder: Bool
    public let suggestedShape: MaterialShapeType
    public let processingDurationMs: Double
}

public struct EndFaceCandidate: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let centerNormalized: Point2D
    public let radiusNormalized: Double

    public init(id: String = UUID().uuidString.lowercased(), centerNormalized: Point2D, radiusNormalized: Double) {
        self.id = id
        self.centerNormalized = centerNormalized
        self.radiusNormalized = radiusNormalized
    }
}

public struct EndFaceDetectionResult: Equatable, Sendable {
    public let candidates: [EndFaceCandidate]
    public let warningJa: String
    public let processingDurationMs: Double
}

/// Pure Swift deterministic segmentation for steel plates (outer boundary + internal holes),
/// high-contrast square reference markers, and bundle end-faces.
/// All coordinates are normalized [0, 1] for easy visual overlay & interactive editing.
public struct PlateContourSegmenter: Sendable {
    public init() {}

    public func segmentPlate(
        from buffer: RGBAImageBuffer,
        excludeMarkerRegion: [Point2D]? = nil
    ) -> PlateSegmentationResult {
        let startNs = DispatchTime.now().uptimeNanoseconds
        let w = buffer.width
        let h = buffer.height

        // 1. Attempt square dark-bordered reference marker detection if not already provided
        let detectedMarker = excludeMarkerRegion ?? detectSquareReferenceMarker(in: buffer)

        // 2. Estimate background color from outer border pixels (excluding marker if present)
        let bg = estimateBorderBackgroundRGB(buffer: buffer)
        let bgThreshold = estimateAdaptiveThreshold(buffer: buffer, bg: bg)

        // 3. Build foreground mask (1 = foreground object, 0 = background)
        var fg = [Bool](repeating: false, count: w * h)
        let markerPolyPixel: Polygon2D? = detectedMarker.map { pts in
            Polygon2D(points: pts.map { Point2D(x: $0.x * Double(w), y: $0.y * Double(h)) })
        }

        for y in 0..<h {
            for x in 0..<w {
                if let mPoly = markerPolyPixel {
                    let bb = mPoly.boundingBox()
                    let fx = Double(x)
                    let fy = Double(y)
                    if fx >= bb.minX - 2 && fx <= bb.maxX + 2 && fy >= bb.minY - 2 && fy <= bb.maxY + 2 {
                        if mPoly.contains(Point2D(x: fx, y: fy), epsilon: 2.0) {
                            continue
                        }
                    }
                }
                let idx = (y * w + x) * 4
                let dr = Double(buffer.bytes[idx]) - bg.0
                let dg = Double(buffer.bytes[idx + 1]) - bg.1
                let db = Double(buffer.bytes[idx + 2]) - bg.2
                let dist = sqrt(dr * dr + dg * dg + db * db)
                if dist >= bgThreshold {
                    fg[y * w + x] = true
                }
            }
        }

        // 4. Find largest foreground connected component (main plate)
        let components = connectedComponents(mask: fg, width: w, height: h)
        guard let mainComponent = components.max(by: { $0.pixels.count < $1.pixels.count }),
              mainComponent.pixels.count >= max(16, (w * h) / 200) else {
            return PlateSegmentationResult(
                outerContourNormalized: nil,
                holesNormalized: [],
                markerCornersNormalized: detectedMarker,
                touchesImageBorder: false,
                suggestedShape: .steelPlate,
                processingDurationMs: elapsedMs(since: startNs)
            )
        }

        var plateMask = [Bool](repeating: false, count: w * h)
        var touchesBorder = false
        for pIdx in mainComponent.pixels {
            plateMask[pIdx] = true
            let x = pIdx % w
            let y = pIdx / w
            if x == 0 || y == 0 || x == w - 1 || y == h - 1 {
                touchesBorder = true
            }
        }

        // 5. Trace outer boundary of plateMask
        let outerPixels = traceOuterBoundary(mask: plateMask, width: w, height: h)
        let outerPoly: Polygon2D?
        if outerPixels.count >= 3 {
            let normPts = outerPixels.map { Point2D(x: $0.x / Double(w), y: $0.y / Double(h)) }
            let simplified = Polygon2D(points: normPts).simplified(epsilon: 0.008)
            outerPoly = simplified.isValidPolygon ? simplified : nil
        } else {
            outerPoly = nil
        }

        // 6. Detect internal holes: background components completely enclosed inside plateMask (do not touch image border)
        var bgMask = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) {
            bgMask[i] = !plateMask[i]
        }
        let bgComponents = connectedComponents(mask: bgMask, width: w, height: h)
        let minHolePixels = max(9, mainComponent.pixels.count / 250)
        var holes: [Polygon2D] = []

        for comp in bgComponents {
            guard comp.pixels.count >= minHolePixels else { continue }
            var touchesImgEdge = false
            for pIdx in comp.pixels {
                let x = pIdx % w
                let y = pIdx / w
                if x == 0 || y == 0 || x == w - 1 || y == h - 1 {
                    touchesImgEdge = true
                    break
                }
            }
            if touchesImgEdge { continue }

            var holeMask = [Bool](repeating: false, count: w * h)
            for pIdx in comp.pixels { holeMask[pIdx] = true }
            let holeBoundary = traceOuterBoundary(mask: holeMask, width: w, height: h)
            if holeBoundary.count >= 3 {
                let normPts = holeBoundary.map { Point2D(x: $0.x / Double(w), y: $0.y / Double(h)) }
                let poly = Polygon2D(points: normPts).simplified(epsilon: 0.006)
                if poly.isValidPolygon {
                    holes.append(poly)
                }
            }
        }

        // Suggest shape heuristic based on aspect ratio of main component
        let bbW = Double(mainComponent.maxX - mainComponent.minX + 1)
        let bbH = Double(mainComponent.maxY - mainComponent.minY + 1)
        let aspect = max(bbW, bbH) / max(1.0, min(bbW, bbH))
        let suggested: MaterialShapeType = (aspect > 5.5 && holes.isEmpty) ? .sectionSteel : .steelPlate

        return PlateSegmentationResult(
            outerContourNormalized: outerPoly,
            holesNormalized: holes,
            markerCornersNormalized: detectedMarker,
            touchesImageBorder: touchesBorder,
            suggestedShape: suggested,
            processingDurationMs: elapsedMs(since: startNs)
        )
    }

    /// Searches for a high-contrast dark-bordered square reference marker (ArUco / calibration square)
    /// containing bright interior detail, returning 4 normalized corners (TL, TR, BR, BL) if found.
    public func detectSquareReferenceMarker(in buffer: RGBAImageBuffer) -> [Point2D]? {
        let w = buffer.width
        let h = buffer.height
        guard w >= 16, h >= 16 else { return nil }

        // Compute grayscale & dark mask
        var darkMask = [Bool](repeating: false, count: w * h)
        var gray = [Double](repeating: 0.0, count: w * h)
        for i in 0..<(w * h) {
            let idx = i * 4
            let lum = 0.2126 * Double(buffer.bytes[idx]) +
                      0.7152 * Double(buffer.bytes[idx + 1]) +
                      0.0722 * Double(buffer.bytes[idx + 2])
            gray[i] = lum
            if lum < 55.0 {
                darkMask[i] = true
            }
        }

        let comps = connectedComponents(mask: darkMask, width: w, height: h)
        let totalPixels = Double(w * h)
        var bestCandidate: (score: Double, corners: [Point2D])? = nil

        for comp in comps {
            let bw = Double(comp.maxX - comp.minX + 1)
            let bh = Double(comp.maxY - comp.minY + 1)
            let boxArea = bw * bh
            // Reasonable marker size: between 0.25% and 18% of image area
            guard boxArea >= totalPixels * 0.0025 && boxArea <= totalPixels * 0.18 else { continue }
            // Roughly square
            let aspect = max(bw, bh) / max(1.0, min(bw, bh))
            guard aspect <= 1.45 else { continue }

            // Check that interior has bright cells (classic ArUco / fiducial pattern) while border is dark
            let innerMinX = comp.minX + max(1, Int(bw * 0.22))
            let innerMaxX = comp.maxX - max(1, Int(bw * 0.22))
            let innerMinY = comp.minY + max(1, Int(bh * 0.22))
            let innerMaxY = comp.maxY - max(1, Int(bh * 0.22))
            guard innerMaxX > innerMinX && innerMaxY > innerMinY else { continue }

            var brightInner = 0
            var totalInner = 0
            for y in innerMinY...innerMaxY {
                for x in innerMinX...innerMaxX {
                    totalInner += 1
                    if gray[y * w + x] > 140.0 {
                        brightInner += 1
                    }
                }
            }
            let brightRatio = Double(brightInner) / Double(max(1, totalInner))
            guard brightRatio >= 0.12 && brightRatio <= 0.85 else { continue }

            // Estimate 4 corners from extreme sums/differences of component pixels
            var tl = (x: comp.minX, y: comp.minY, best: Int.max)
            var tr = (x: comp.maxX, y: comp.minY, best: Int.min)
            var br = (x: comp.maxX, y: comp.maxY, best: Int.min)
            var bl = (x: comp.minX, y: comp.maxY, best: Int.max)

            for pIdx in comp.pixels {
                let x = pIdx % w
                let y = pIdx / w
                let sum = x + y
                let diff = x - y
                if sum < tl.best { tl = (x, y, sum) }
                if diff > tr.best { tr = (x, y, diff) }
                if sum > br.best { br = (x, y, sum) }
                if diff < bl.best { bl = (x, y, diff) }
            }

            let corners = [
                Point2D(x: Double(tl.x) / Double(w), y: Double(tl.y) / Double(h)),
                Point2D(x: Double(tr.x) / Double(w), y: Double(tr.y) / Double(h)),
                Point2D(x: Double(br.x) / Double(w), y: Double(br.y) / Double(h)),
                Point2D(x: Double(bl.x) / Double(w), y: Double(bl.y) / Double(h))
            ]
            let poly = Polygon2D(points: corners)
            guard poly.isValidPolygon && !poly.hasSelfIntersection() else { continue }

            let score = boxArea * (1.0 / aspect)
            if bestCandidate == nil || score > bestCandidate!.score {
                bestCandidate = (score, corners)
            }
        }

        return bestCandidate?.corners
    }

    /// Detects circular/compact end-face candidates for pipe/round bar bundles (QTY-10).
    /// Always flags that hidden/occluded pieces require user confirmation.
    public func detectEndFaceCandidates(in buffer: RGBAImageBuffer) -> EndFaceDetectionResult {
        let startNs = DispatchTime.now().uptimeNanoseconds
        let w = buffer.width
        let h = buffer.height
        let bg = estimateBorderBackgroundRGB(buffer: buffer)
        let threshold = estimateAdaptiveThreshold(buffer: buffer, bg: bg)

        var fg = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let idx = (y * w + x) * 4
                let dr = Double(buffer.bytes[idx]) - bg.0
                let dg = Double(buffer.bytes[idx + 1]) - bg.1
                let db = Double(buffer.bytes[idx + 2]) - bg.2
                if sqrt(dr * dr + dg * dg + db * db) >= threshold {
                    fg[y * w + x] = true
                }
            }
        }

        let comps = connectedComponents(mask: fg, width: w, height: h)
        let minPixels = max(12, (w * h) / 400)
        var candidates: [EndFaceCandidate] = []

        for comp in comps {
            guard comp.pixels.count >= minPixels else { continue }
            let bw = Double(comp.maxX - comp.minX + 1)
            let bh = Double(comp.maxY - comp.minY + 1)
            let aspect = max(bw, bh) / max(1.0, min(bw, bh))
            guard aspect <= 1.65 else { continue }

            let cx = (Double(comp.minX + comp.maxX) * 0.5) / Double(w)
            let cy = (Double(comp.minY + comp.maxY) * 0.5) / Double(h)
            let radius = (0.25 * (bw + bh)) / Double(max(w, h))
            candidates.append(EndFaceCandidate(centerNormalized: Point2D(x: cx, y: cy), radiusNormalized: radius))
        }

        return EndFaceDetectionResult(
            candidates: candidates,
            warningJa: "可視端面からの本数候補（\(candidates.count)本）です。死角・重なりで隠れた本数や奥行き長さは必ず手動で確認してください。",
            processingDurationMs: elapsedMs(since: startNs)
        )
    }

    // MARK: - Internal Helpers

    private struct Component {
        var pixels: [Int]
        var minX: Int
        var maxX: Int
        var minY: Int
        var maxY: Int
    }

    private func estimateBorderBackgroundRGB(buffer: RGBAImageBuffer) -> (Double, Double, Double) {
        let w = buffer.width
        let h = buffer.height
        var sumR = 0.0, sumG = 0.0, sumB = 0.0
        var count = 0
        for x in 0..<w {
            for y in [0, h - 1] {
                let idx = (y * w + x) * 4
                sumR += Double(buffer.bytes[idx])
                sumG += Double(buffer.bytes[idx + 1])
                sumB += Double(buffer.bytes[idx + 2])
                count += 1
            }
        }
        for y in 1..<max(1, h - 1) {
            for x in [0, w - 1] {
                let idx = (y * w + x) * 4
                sumR += Double(buffer.bytes[idx])
                sumG += Double(buffer.bytes[idx + 1])
                sumB += Double(buffer.bytes[idx + 2])
                count += 1
            }
        }
        let n = Double(max(1, count))
        return (sumR / n, sumG / n, sumB / n)
    }

    private func estimateAdaptiveThreshold(buffer: RGBAImageBuffer, bg: (Double, Double, Double)) -> Double {
        let w = buffer.width
        let h = buffer.height
        var borderDists: [Double] = []
        borderDists.reserveCapacity(2 * (w + h))
        for x in 0..<w {
            for y in [0, h - 1] {
                let idx = (y * w + x) * 4
                let dr = Double(buffer.bytes[idx]) - bg.0
                let dg = Double(buffer.bytes[idx + 1]) - bg.1
                let db = Double(buffer.bytes[idx + 2]) - bg.2
                borderDists.append(sqrt(dr * dr + dg * dg + db * db))
            }
        }
        let meanDist = borderDists.reduce(0, +) / Double(max(1, borderDists.count))
        return max(32.0, min(95.0, meanDist * 2.2 + 24.0))
    }

    private func connectedComponents(mask: [Bool], width w: Int, height h: Int) -> [Component] {
        var visited = [Bool](repeating: false, count: w * h)
        var results: [Component] = []
        var queue = [Int]()
        queue.reserveCapacity(256)

        for start in 0..<(w * h) {
            guard mask[start] && !visited[start] else { continue }
            visited[start] = true
            queue.removeAll(keepingCapacity: true)
            queue.append(start)

            var pixels: [Int] = []
            var minX = start % w, maxX = minX
            var minY = start / w, maxY = minY
            var head = 0

            while head < queue.count {
                let cur = queue[head]
                head += 1
                pixels.append(cur)

                let cx = cur % w
                let cy = cur / w
                if cx < minX { minX = cx }
                if cx > maxX { maxX = cx }
                if cy < minY { minY = cy }
                if cy > maxY { maxY = cy }

                // 4-connected neighbors
                if cx > 0 {
                    let n = cur - 1
                    if mask[n] && !visited[n] { visited[n] = true; queue.append(n) }
                }
                if cx + 1 < w {
                    let n = cur + 1
                    if mask[n] && !visited[n] { visited[n] = true; queue.append(n) }
                }
                if cy > 0 {
                    let n = cur - w
                    if mask[n] && !visited[n] { visited[n] = true; queue.append(n) }
                }
                if cy + 1 < h {
                    let n = cur + w
                    if mask[n] && !visited[n] { visited[n] = true; queue.append(n) }
                }
            }

            results.append(Component(pixels: pixels, minX: minX, maxX: maxX, minY: minY, maxY: maxY))
        }
        return results
    }

    /// Moore-Neighbor contour tracing returning ordered pixel boundary points of a single binary component.
    private func traceOuterBoundary(mask: [Bool], width w: Int, height h: Int) -> [Point2D] {
        // Find top-most, then left-most foreground pixel
        var startX = -1
        var startY = -1
        outerLoop: for y in 0..<h {
            for x in 0..<w {
                if mask[y * w + x] {
                    startX = x
                    startY = y
                    break outerLoop
                }
            }
        }
        guard startX >= 0 else { return [] }

        // 8-connected clockwise offsets starting from West (-1, 0)
        let dx = [-1, -1, 0, 1, 1, 1, 0, -1]
        let dy = [0, -1, -1, -1, 0, 1, 1, 1]

        var boundary: [Point2D] = [Point2D(x: Double(startX) + 0.5, y: Double(startY) + 0.5)]
        var cx = startX
        var cy = startY
        var backtrackDir = 0 // came from West (outside)
        let maxSteps = max(128, (w + h) * 8)

        for _ in 0..<maxSteps {
            var foundNext = false
            for step in 0..<8 {
                let dir = (backtrackDir + step) % 8
                let nx = cx + dx[dir]
                let ny = cy + dy[dir]
                if nx >= 0 && nx < w && ny >= 0 && ny < h && mask[ny * w + nx] {
                    cx = nx
                    cy = ny
                    backtrackDir = (dir + 5) % 8
                    foundNext = true
                    break
                }
            }
            if !foundNext || (cx == startX && cy == startY) {
                break
            }
            boundary.append(Point2D(x: Double(cx) + 0.5, y: Double(cy) + 0.5))
        }

        return boundary
    }

    private func elapsedMs(since startNs: UInt64) -> Double {
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
        return (elapsed * 100.0).rounded() / 100.0
    }
}
