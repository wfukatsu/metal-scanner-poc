import Foundation

// MARK: - CAD Export (SVG & DXF in mm) and Import/Validation (QTY-12, REU-02, NFR-07, AT-17)

public enum CADFormat: String, Codable, Equatable, Sendable {
    case svg
    case dxf
    case parametric
}

public enum CADIOError: Error, Equatable, Sendable, LocalizedError {
    case invalidContour(String)
    case unsupportedOrEmptyFile
    case invalidNumericValue(String)
    case unclosedContour
    case selfIntersectingContour
    case unsafeContentDetected

    public var errorDescription: String? {
        switch self {
        case .invalidContour(let detail): return "輪郭データエラー: \(detail)"
        case .unsupportedOrEmptyFile: return "SVG/DXF から有効な2D閉輪郭を読み取れませんでした。"
        case .invalidNumericValue(let detail): return "数値フォーマットが不正です: \(detail)"
        case .unclosedContour: return "閉じていない輪郭が含まれています。"
        case .selfIntersectingContour: return "自己交差する輪郭は利用できません。"
        case .unsafeContentDetected: return "安全でないスクリプト・命令要素が検出されたため読込みを拒否しました。"
        }
    }
}

public struct CADPartContour: Codable, Equatable, Sendable {
    public let name: String
    public let format: CADFormat
    public let unit: String
    public let scaleToMM: Double
    public let outerContourMM: Polygon2D
    public let holesMM: [Polygon2D]

    public var netAreaMM2: Double {
        max(0.0, outerContourMM.area() - holesMM.reduce(0.0) { $0 + $1.area() })
    }

    public var netAreaM2: Double {
        netAreaMM2 * 1e-6
    }

    public init(
        name: String,
        format: CADFormat,
        unit: String = "mm",
        scaleToMM: Double = 1.0,
        outerContourMM: Polygon2D,
        holesMM: [Polygon2D] = []
    ) {
        self.name = name
        self.format = format
        self.unit = unit
        self.scaleToMM = scaleToMM
        self.outerContourMM = outerContourMM
        self.holesMM = holesMM
    }
}

public struct ContourCADExporter: Sendable {
    public init() {}

    /// Exports outer contour and internal holes to SVG strictly preserving mm dimensions,
    /// scale, origin, and outer/hole separation (QTY-12, AT-17).
    public func exportSVG(
        geometry: ContourGeometryMM,
        measurementId: String? = nil,
        title: String = "Metal Scanner PoC Remnant Contour"
    ) throws -> String {
        let outer = Polygon2D(points: geometry.outerContour)
        guard outer.isValidPolygon else {
            throw CADIOError.invalidContour("外周輪郭に3頂点以上が必要です。")
        }

        let bb = outer.boundingBox()
        let widthMM = max(1.0, bb.width)
        let heightMM = max(1.0, bb.height)
        let offsetX = bb.minX
        let offsetY = bb.minY

        func formatPoints(_ pts: [Point2D]) -> String {
            pts.map { p in
                let x = p.x - offsetX
                let y = p.y - offsetY
                return String(format: "%.3f,%.3f", x, y)
            }.joined(separator: " ")
        }

        var lines: [String] = []
        lines.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)
        lines.append(
            String(
                format: #"<svg xmlns="http://www.w3.org/2000/svg" width="%.3fmm" height="%.3fmm" viewBox="0 0 %.3f %.3f" data-unit="mm" data-origin="%@">"#,
                widthMM, heightMM, widthMM, heightMM, escapeXML(geometry.coordinateOrigin)
            )
        )
        lines.append("  <title>\(escapeXML(title))</title>")
        lines.append("  <desc>measurement_id=\(escapeXML(measurementId ?? "none")); unit=mm; \(escapeXML(MetalScannerConstants.quantityDisclaimerText))</desc>")
        lines.append("  <g id=\"outer_contour\" fill=\"none\" stroke=\"#0055cc\" stroke-width=\"1\">")
        lines.append("    <polygon id=\"outer_0\" points=\"\(formatPoints(outer.points))\" />")
        lines.append("  </g>")
        lines.append("  <g id=\"holes\" fill=\"none\" stroke=\"#cc2200\" stroke-width=\"1\">")
        for (idx, holePts) in geometry.holes.enumerated() {
            let hole = Polygon2D(points: holePts)
            if hole.isValidPolygon {
                lines.append("    <polygon id=\"hole_\(idx)\" points=\"\(formatPoints(hole.points))\" />")
            }
        }
        lines.append("  </g>")
        lines.append("</svg>")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Exports outer contour and internal holes to ASCII DXF (AC1015 / AutoCAD 2000) with
    /// `$INSUNITS = 4` (millimeters), `OUTER_CONTOUR` and `HOLES` layers, and closed `LWPOLYLINE` entities (QTY-12, AT-17).
    public func exportDXF(
        geometry: ContourGeometryMM,
        measurementId: String? = nil
    ) throws -> String {
        let outer = Polygon2D(points: geometry.outerContour)
        guard outer.isValidPolygon else {
            throw CADIOError.invalidContour("外周輪郭に3頂点以上が必要です。")
        }

        let bb = outer.boundingBox()
        let offsetX = bb.minX
        let offsetY = bb.minY

        var out: [String] = []
        func pair(_ code: Int, _ value: String) {
            out.append("\(code)")
            out.append(value)
        }

        // HEADER section
        pair(999, "Metal Scanner PoC DXF Export (unit=mm, measurement_id=\(measurementId ?? "none"))")
        pair(0, "SECTION")
        pair(2, "HEADER")
        pair(9, "$ACADVER")
        pair(1, "AC1015")
        pair(9, "$INSUNITS")
        pair(70, "4") // 4 = Millimeters
        pair(9, "$MEASUREMENT")
        pair(70, "1") // 1 = Metric
        pair(0, "ENDSEC")

        // TABLES section (Layers)
        pair(0, "SECTION")
        pair(2, "TABLES")
        pair(0, "TABLE")
        pair(2, "LAYER")
        pair(70, "2")
        // Outer layer
        pair(0, "LAYER")
        pair(2, "OUTER_CONTOUR")
        pair(70, "0")
        pair(62, "5") // Blue
        pair(6, "CONTINUOUS")
        // Holes layer
        pair(0, "LAYER")
        pair(2, "HOLES")
        pair(70, "0")
        pair(62, "1") // Red
        pair(6, "CONTINUOUS")
        pair(0, "ENDTAB")
        pair(0, "ENDSEC")

        // ENTITIES section
        pair(0, "SECTION")
        pair(2, "ENTITIES")

        func appendPolyline(layer: String, points: [Point2D]) {
            pair(0, "LWPOLYLINE")
            pair(8, layer)
            pair(90, "\(points.count)")
            pair(70, "1") // 1 = Closed polyline
            for p in points {
                pair(10, String(format: "%.4f", p.x - offsetX))
                pair(20, String(format: "%.4f", p.y - offsetY))
            }
        }

        appendPolyline(layer: "OUTER_CONTOUR", points: outer.points)
        for holePts in geometry.holes {
            let hole = Polygon2D(points: holePts)
            if hole.isValidPolygon {
                appendPolyline(layer: "HOLES", points: hole.points)
            }
        }

        pair(0, "ENDSEC")
        pair(0, "EOF")
        return out.joined(separator: "\n") + "\n"
    }

    private func escapeXML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// Strict, non-executing parser for untrusted SVG and DXF 2D closed contours (REU-02, NFR-07, AT-17).
public struct CADContourImporter: Sendable {
    public init() {}

    public func importSVG(_ svgText: String, name: String = "imported.svg", scaleOverride: Double = 1.0) throws -> CADPartContour {
        let lower = svgText.lowercased()
        // Reject script / external entity / event handler payloads (NFR-07)
        if lower.contains("<script") || lower.contains("javascript:") || lower.contains("<!entity") || lower.contains("onload=") {
            throw CADIOError.unsafeContentDetected
        }
        guard scaleOverride > 0 && scaleOverride.isFinite else {
            throw CADIOError.invalidNumericValue("scaleOverride")
        }

        let unitScale = detectSVGUnitScaleToMM(svgText) * scaleOverride
        var outerPolys: [Polygon2D] = []
        var holePolys: [Polygon2D] = []

        // Parse <polygon ... points="..." />
        let polygonRegex = try! NSRegularExpression(pattern: #"<polygon\b([^>]*)>"#, options: [.caseInsensitive])
        let nsText = svgText as NSString
        for match in polygonRegex.matches(in: svgText, range: NSRange(location: 0, length: nsText.length)) {
            let attrs = nsText.substring(with: match.range(at: 1))
            guard let ptsStr = extractAttribute("points", from: attrs) else { continue }
            let pts = try parseSVGPointList(ptsStr, scale: unitScale)
            let poly = Polygon2D(points: pts)
            try validatePolygon(poly)
            let idAttr = extractAttribute("id", from: attrs)?.lowercased() ?? ""
            if idAttr.contains("hole") {
                holePolys.append(poly)
            } else {
                outerPolys.append(poly)
            }
        }

        // Parse <rect x="..." y="..." width="..." height="..." />
        let rectRegex = try! NSRegularExpression(pattern: #"<rect\b([^>]*)>"#, options: [.caseInsensitive])
        for match in rectRegex.matches(in: svgText, range: NSRange(location: 0, length: nsText.length)) {
            let attrs = nsText.substring(with: match.range(at: 1))
            let x = (extractAttribute("x", from: attrs).flatMap(Double.init) ?? 0.0) * unitScale
            let y = (extractAttribute("y", from: attrs).flatMap(Double.init) ?? 0.0) * unitScale
            guard let wRaw = extractAttribute("width", from: attrs).flatMap(Double.init),
                  let hRaw = extractAttribute("height", from: attrs).flatMap(Double.init),
                  wRaw > 0, hRaw > 0 else {
                continue
            }
            let poly = Polygon2D.rectangle(x: x, y: y, width: wRaw * unitScale, height: hRaw * unitScale)
            let idAttr = extractAttribute("id", from: attrs)?.lowercased() ?? ""
            if idAttr.contains("hole") {
                holePolys.append(poly)
            } else {
                outerPolys.append(poly)
            }
        }

        // Parse simple closed <path d="M ... L ... Z" />
        let pathRegex = try! NSRegularExpression(pattern: #"<path\b([^>]*)>"#, options: [.caseInsensitive])
        for match in pathRegex.matches(in: svgText, range: NSRange(location: 0, length: nsText.length)) {
            let attrs = nsText.substring(with: match.range(at: 1))
            guard let d = extractAttribute("d", from: attrs) else { continue }
            let poly = try parseSimpleSVGPath(d, scale: unitScale)
            try validatePolygon(poly)
            let idAttr = extractAttribute("id", from: attrs)?.lowercased() ?? ""
            if idAttr.contains("hole") {
                holePolys.append(poly)
            } else {
                outerPolys.append(poly)
            }
        }

        return try assemblePart(name: name, format: .svg, unit: "mm", scaleToMM: unitScale, outerCandidates: outerPolys, explicitHoles: holePolys)
    }

    public func importDXF(_ dxfText: String, name: String = "imported.dxf", scaleOverride: Double = 1.0) throws -> CADPartContour {
        guard scaleOverride > 0 && scaleOverride.isFinite else {
            throw CADIOError.invalidNumericValue("scaleOverride")
        }

        let lines = dxfText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var pairs: [(Int, String)] = []
        var idx = 0
        while idx + 1 < lines.count {
            let codeStr = lines[idx].trimmingCharacters(in: .whitespaces)
            let valStr = lines[idx + 1].trimmingCharacters(in: .whitespaces)
            if let code = Int(codeStr) {
                pairs.append((code, valStr))
                idx += 2
            } else {
                idx += 1
            }
        }

        // Detect $INSUNITS from HEADER (4=mm, 5=cm, 6=m, 1=inch)
        var insunits = 4
        for i in 0..<pairs.count {
            if pairs[i].0 == 9 && pairs[i].1 == "$INSUNITS" && i + 1 < pairs.count && pairs[i + 1].0 == 70 {
                insunits = Int(pairs[i + 1].1) ?? 4
            }
        }
        let unitScaleToMM: Double
        switch insunits {
        case 1: unitScaleToMM = 25.4
        case 5: unitScaleToMM = 10.0
        case 6: unitScaleToMM = 1000.0
        default: unitScaleToMM = 1.0
        }
        let totalScale = unitScaleToMM * scaleOverride

        var outerCandidates: [Polygon2D] = []
        var explicitHoles: [Polygon2D] = []

        var i = 0
        while i < pairs.count {
            let (code, val) = pairs[i]
            if code == 0 && val.uppercased() == "LWPOLYLINE" {
                var layer = ""
                var flags = 0
                var pts: [Point2D] = []
                var pendingX: Double? = nil
                i += 1
                while i < pairs.count && pairs[i].0 != 0 {
                    let (c, v) = pairs[i]
                    switch c {
                    case 8: layer = v.uppercased()
                    case 70: flags = Int(v) ?? 0
                    case 10:
                        guard let x = Double(v), x.isFinite else { throw CADIOError.invalidNumericValue(v) }
                        pendingX = x * totalScale
                    case 20:
                        guard let y = Double(v), y.isFinite else { throw CADIOError.invalidNumericValue(v) }
                        if let x = pendingX {
                            pts.append(Point2D(x: x, y: y * totalScale))
                            pendingX = nil
                        }
                    default: break
                    }
                    i += 1
                }
                let isClosedFlag = (flags & 1) == 1
                let isClosingPointSame = pts.count >= 4 &&
                    Geometry2D.distance(pts.first!, pts.last!) < 1e-4
                guard isClosedFlag || isClosingPointSame else {
                    throw CADIOError.unclosedContour
                }
                let poly = Polygon2D(points: pts)
                try validatePolygon(poly)
                if layer.contains("HOLE") {
                    explicitHoles.append(poly)
                } else {
                    outerCandidates.append(poly)
                }
            } else {
                i += 1
            }
        }

        return try assemblePart(name: name, format: .dxf, unit: "mm", scaleToMM: totalScale, outerCandidates: outerCandidates, explicitHoles: explicitHoles)
    }

    private func assemblePart(
        name: String,
        format: CADFormat,
        unit: String,
        scaleToMM: Double,
        outerCandidates: [Polygon2D],
        explicitHoles: [Polygon2D]
    ) throws -> CADPartContour {
        let allPolys = outerCandidates + explicitHoles
        guard !allPolys.isEmpty else {
            throw CADIOError.unsupportedOrEmptyFile
        }
        // Largest polygon is outer contour; others inside it become holes
        let sortedOuter = (outerCandidates.isEmpty ? allPolys : outerCandidates).sorted { $0.area() > $1.area() }
        let mainOuter = sortedOuter[0]
        var holes = explicitHoles
        for extra in sortedOuter.dropFirst() {
            if mainOuter.contains(extra.centroid()) {
                holes.append(extra)
            }
        }
        return CADPartContour(
            name: name,
            format: format,
            unit: unit,
            scaleToMM: scaleToMM,
            outerContourMM: mainOuter.normalizedCCW(),
            holesMM: holes
        )
    }

    private func validatePolygon(_ poly: Polygon2D) throws {
        guard poly.isValidPolygon else {
            throw CADIOError.invalidContour("3頂点以上の面積が正の閉輪郭が必要です。")
        }
        if poly.hasSelfIntersection() {
            throw CADIOError.selfIntersectingContour
        }
    }

    private func detectSVGUnitScaleToMM(_ svgText: String) -> Double {
        if let widthAttr = extractAttribute("width", from: svgText)?.lowercased() {
            if widthAttr.hasSuffix("cm") { return 10.0 }
            if widthAttr.hasSuffix("in") { return 25.4 }
            if widthAttr.hasSuffix("mm") { return 1.0 }
        }
        return 1.0
    }

    private func extractAttribute(_ name: String, from fragment: String) -> String? {
        let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*"([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = fragment as NSString
        guard let match = regex.firstMatch(in: fragment, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    private func parseSVGPointList(_ str: String, scale: Double) throws -> [Point2D] {
        let tokens = str
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
        guard tokens.count >= 6 && tokens.count % 2 == 0 else {
            throw CADIOError.invalidContour("SVG points の頂点数が不足または奇数です。")
        }
        var pts: [Point2D] = []
        var i = 0
        while i < tokens.count {
            guard let x = Double(tokens[i]), let y = Double(tokens[i + 1]), x.isFinite, y.isFinite else {
                throw CADIOError.invalidNumericValue(String(tokens[i]))
            }
            pts.append(Point2D(x: x * scale, y: y * scale))
            i += 2
        }
        return pts
    }

    private func parseSimpleSVGPath(_ d: String, scale: Double) throws -> Polygon2D {
        let trimmed = d.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.uppercased().contains("Z") else {
            throw CADIOError.unclosedContour
        }
        let cleaned = trimmed
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "M", with: " M ")
            .replacingOccurrences(of: "L", with: " L ")
            .replacingOccurrences(of: "H", with: " H ")
            .replacingOccurrences(of: "V", with: " V ")
            .replacingOccurrences(of: "Z", with: " Z ")
            .replacingOccurrences(of: "m", with: " M ")
            .replacingOccurrences(of: "l", with: " L ")
            .replacingOccurrences(of: "z", with: " Z ")
        let tokens = cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var pts: [Point2D] = []
        var cmd = ""
        var cur = Point2D(x: 0, y: 0)
        var i = 0
        while i < tokens.count {
            let t = tokens[i]
            if ["M", "L", "H", "V", "Z"].contains(t) {
                cmd = t
                i += 1
                continue
            }
            switch cmd {
            case "M", "L":
                guard i + 1 < tokens.count, let x = Double(tokens[i]), let y = Double(tokens[i + 1]) else {
                    throw CADIOError.invalidNumericValue(t)
                }
                cur = Point2D(x: x * scale, y: y * scale)
                pts.append(cur)
                i += 2
            case "H":
                guard let x = Double(t) else { throw CADIOError.invalidNumericValue(t) }
                cur = Point2D(x: x * scale, y: cur.y)
                pts.append(cur)
                i += 1
            case "V":
                guard let y = Double(t) else { throw CADIOError.invalidNumericValue(t) }
                cur = Point2D(x: cur.x, y: y * scale)
                pts.append(cur)
                i += 1
            default:
                i += 1
            }
        }
        return Polygon2D(points: pts)
    }
}

// MARK: - CSV Export (COM-09, FR-17)

public struct CSVExporter: Sendable {
    public init() {}

    public func exportIdentifyScansCSV(_ records: [ScanRecord]) -> String {
        var rows: [String] = [
            "scan_id,timestamp,mode,local_predicted_class,local_ms,coreml_predicted_class,ai_status,ai_predicted_class,ai_ms,comparison_status,ground_truth_status,ground_truth_class,magnetic_delta_ut,specimen_id,surface_condition"
        ]
        let iso = ISO8601DateFormatter()
        for r in records {
            let cols: [String] = [
                r.scanId,
                iso.string(from: r.timestamp),
                r.mode.rawValue,
                r.localResult.predictedClass.rawValue,
                String(format: "%.2f", r.localResult.inferenceDurationMs),
                r.coreMLResult?.predictedClass?.rawValue ?? "",
                r.aiResult.status.rawValue,
                r.aiResult.predictedClass?.rawValue ?? "",
                r.aiResult.responseDurationMs.map { String(format: "%.2f", $0) } ?? "",
                r.comparison.status.rawValue,
                r.groundTruth.status.rawValue,
                r.groundTruth.materialClass?.rawValue ?? "",
                r.features.magneticField.deltaMicroTesla.map { String(format: "%.2f", $0) } ?? "",
                r.provenance?.specimenId ?? "",
                r.provenance?.surfaceCondition ?? ""
            ]
            rows.append(cols.map(csvEscape).joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    public func exportMeasurementsCSV(_ records: [RemainingQuantityRecord]) -> String {
        var rows: [String] = [
            "measurement_id,scan_id,timestamp,shape_type,status,calibration_method,material_class,material_grade,density_kg_m3,thickness_mm,area_m2,volume_m3,total_length_m,count,estimated_weight_kg,remaining_ratio_pct,actual_area_m2,actual_weight_kg,ground_truth_status,processing_ms,source_identify_scan_id"
        ]
        let iso = ISO8601DateFormatter()
        for r in records {
            let cols: [String] = [
                r.measurementId,
                r.scanId,
                iso.string(from: r.timestamp),
                r.shapeType.rawValue,
                r.status.rawValue,
                r.calibrationMethod.rawValue,
                r.materialClass?.rawValue ?? "",
                r.materialGrade ?? "",
                r.densityKgPerM3.map { String(format: "%.1f", $0) } ?? "",
                r.dimensions.thicknessMM.map { String(format: "%.2f", $0) } ?? "",
                r.areaM2.map { String(format: "%.6f", $0) } ?? "",
                r.volumeM3.map { String(format: "%.6f", $0) } ?? "",
                r.totalLengthM.map { String(format: "%.3f", $0) } ?? "",
                r.count.map(String.init) ?? "",
                r.estimatedWeightKg.map { String(format: "%.3f", $0) } ?? "",
                r.remainingRatioPercent.map { String(format: "%.2f", $0) } ?? "",
                r.groundTruth.actualAreaM2.map { String(format: "%.6f", $0) } ?? "",
                r.groundTruth.actualWeightKg.map { String(format: "%.3f", $0) } ?? "",
                r.groundTruth.confirmationStatus.rawValue,
                r.processingDurationMs.map { String(format: "%.2f", $0) } ?? "",
                r.sourceIdentifyScanId ?? ""
            ]
            rows.append(cols.map(csvEscape).joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    private func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}
