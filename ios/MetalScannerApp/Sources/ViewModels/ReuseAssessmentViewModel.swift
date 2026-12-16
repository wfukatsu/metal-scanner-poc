import Foundation
import MetalScannerCore
import SwiftUI

/// ViewModel for Reuse Assessment Mode (Phase 5 / P2, REU-01..REU-07).
/// Operates exclusively on saved remnant measurements and validated CAD contours — never displays fabricated sample data.
@MainActor
public final class ReuseAssessmentViewModel: ObservableObject {
    @Published public var selectedRemnantId: String? = nil

    // CAD part input (file import OR parametric closed 2D shape in mm)
    @Published public var importedPartContour: CADPartContour? = nil
    @Published public var partNameText: String = "切出し部材"
    @Published public var parametricWidthMMText: String = "250"
    @Published public var parametricHeightMMText: String = "180"
    @Published public var requiredMaterialClass: MaterialClass? = nil
    @Published public var requiredThicknessMMText: String = ""
    @Published public var thicknessToleranceMMText: String = "0.2"

    // Nesting constraints (REU-04, REU-07)
    @Published public var kerfWidthMMText: String = "3.0"
    @Published public var edgeMarginMMText: String = "5.0"
    @Published public var safetyMarginMMText: String = "5.0"
    @Published public var allow90Rotation: Bool = true
    @Published public var allow180Rotation: Bool = false

    // Assessment result & decision (REU-05, REU-06)
    @Published public var currentAssessment: ReuseAssessmentRecord? = nil
    @Published public var userNoteText: String = ""
    @Published public var errorMessage: String? = nil
    @Published public var statusMessage: String? = nil
    @Published public var exportedJSONURL: URL? = nil
    @Published public var hasUnsavedChanges: Bool = false

    public let historyStore: RecordHistoryStore
    private let importer = CADContourImporter()
    private let engine = ReuseAssessmentEngine()

    public init(historyStore: RecordHistoryStore) {
        self.historyStore = historyStore
    }

    public var availableRemnants: [RemainingQuantityRecord] {
        historyStore.savedRemnantPlates
    }

    public var selectedRemnant: RemainingQuantityRecord? {
        if let id = selectedRemnantId {
            return availableRemnants.first { $0.measurementId == id }
        }
        return availableRemnants.first
    }

    public func importCADFile(from url: URL) {
        errorMessage = nil
        statusMessage = nil
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let ext = url.pathExtension.lowercased()
            let contour: CADPartContour
            if ext == "dxf" {
                contour = try importer.importDXF(text, name: url.lastPathComponent)
            } else if ext == "svg" {
                contour = try importer.importSVG(text, name: url.lastPathComponent)
            } else {
                throw CADIOError.unsupportedOrEmptyFile
            }
            importedPartContour = contour
            partNameText = url.deletingPathExtension().lastPathComponent
            statusMessage = "CADファイル「\(url.lastPathComponent)」を読み込みました（面積 \(QuantityCalculator.formatAreaM2(contour.netAreaM2))）。"
            hasUnsavedChanges = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func clearImportedCAD() {
        importedPartContour = nil
        hasUnsavedChanges = true
    }

    public func runAssessment() {
        errorMessage = nil
        statusMessage = nil
        exportedJSONURL = nil

        guard let remnant = selectedRemnant else {
            errorMessage = "対象となる保存済み端材がありません。先に「残量計測」モードで鋼板・端材を校正・保存してください。"
            return
        }

        let partContour: CADPartContour
        if let imported = importedPartContour {
            partContour = imported
        } else {
            guard let w = Double(parametricWidthMMText.trimmingCharacters(in: .whitespaces)),
                  let h = Double(parametricHeightMMText.trimmingCharacters(in: .whitespaces)),
                  w > 0, h > 0 else {
                errorMessage = "部材の幅・高さ（mm）には 0 より大きい値を入力してください。"
                return
            }
            partContour = CADPartContour(
                name: "parametric_\(Int(w))x\(Int(h))mm",
                format: .parametric,
                outerContourMM: Polygon2D.rectangle(width: w, height: h)
            )
        }

        let reqThickness = Double(requiredThicknessMMText.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
        let tol = Double(thicknessToleranceMMText.trimmingCharacters(in: .whitespaces)) ?? 0.2
        let kerf = max(0.0, Double(kerfWidthMMText.trimmingCharacters(in: .whitespaces)) ?? 3.0)
        let edge = max(0.0, Double(edgeMarginMMText.trimmingCharacters(in: .whitespaces)) ?? 5.0)
        let safety = max(0.0, Double(safetyMarginMMText.trimmingCharacters(in: .whitespaces)) ?? 5.0)

        var rotations: [Double] = [0.0]
        if allow90Rotation { rotations.append(90.0) }
        if allow180Rotation {
            rotations.append(180.0)
            if allow90Rotation { rotations.append(270.0) }
        }

        let req = CADPartRequirement(
            partName: partNameText.isEmpty ? partContour.name : partNameText,
            requiredMaterialClass: requiredMaterialClass,
            requiredThicknessMM: reqThickness,
            thicknessToleranceMM: tol,
            contour: partContour
        )
        let constraints = ReuseNestingConstraints(
            kerfWidthMM: kerf,
            edgeMarginMM: edge,
            safetyUncertaintyMarginMM: safety,
            allowedRotationsDeg: rotations,
            searchStepMM: 15.0
        )

        currentAssessment = engine.assess(remnant: remnant, part: req, constraints: constraints)
        hasUnsavedChanges = true
    }

    public func recordDecision(_ decision: ReuseUserDecision) {
        guard var assessment = currentAssessment else { return }
        assessment.userDecision = decision
        assessment.userNote = userNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : userNoteText
        currentAssessment = assessment
        historyStore.saveReuseAssessment(assessment)
        hasUnsavedChanges = false
        statusMessage = "再利用判定結果（\(decision.displayNameJa)）を保存しました。"
    }

    public func prepareJSONExport() {
        guard let assessment = currentAssessment else { return }
        historyStore.saveReuseAssessment(assessment)
        do {
            exportedJSONURL = try historyStore.exportReuseJSONFile(assessment)
            hasUnsavedChanges = false
            statusMessage = "再利用判定JSONを生成しました。"
        } catch {
            errorMessage = "JSON出力に失敗しました: \(error.localizedDescription)"
        }
    }

    public func discardUnsavedChanges() {
        currentAssessment = nil
        importedPartContour = nil
        errorMessage = nil
        statusMessage = nil
        exportedJSONURL = nil
        hasUnsavedChanges = false
    }
}
