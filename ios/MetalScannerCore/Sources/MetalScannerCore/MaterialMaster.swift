import Foundation

// MARK: - Material Master Catalog (Req 6.3, QTY-06, QTY-15)

public struct MaterialDensityEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let materialClass: MaterialClass
    public let grade: String
    public let displayNameJa: String
    public let densityKgPerM3: Double
    public let note: String

    public init(
        id: String,
        materialClass: MaterialClass,
        grade: String,
        displayNameJa: String,
        densityKgPerM3: Double,
        note: String = "代表値（規格・合金により異なります）"
    ) {
        self.id = id
        self.materialClass = materialClass
        self.grade = grade
        self.displayNameJa = displayNameJa
        self.densityKgPerM3 = densityKgPerM3
        self.note = note
    }
}

public struct SectionSteelStandard: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let designation: String
    public let categoryJa: String
    public let unitWeightKgPerM: Double
    public let heightMM: Double
    public let widthMM: Double
    public let standardRef: String

    public init(
        id: String,
        designation: String,
        categoryJa: String,
        unitWeightKgPerM: Double,
        heightMM: Double,
        widthMM: Double,
        standardRef: String = "JIS G 3192 参考値"
    ) {
        self.id = id
        self.designation = designation
        self.categoryJa = categoryJa
        self.unitWeightKgPerM = unitWeightKgPerM
        self.heightMM = heightMM
        self.widthMM = widthMM
        self.standardRef = standardRef
    }
}

public struct ScrapBulkDensityPreset: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let nameJa: String
    public let minKgPerM3: Double
    public let maxKgPerM3: Double
    public let note: String

    public init(id: String, nameJa: String, minKgPerM3: Double, maxKgPerM3: Double, note: String) {
        self.id = id
        self.nameJa = nameJa
        self.minKgPerM3 = minKgPerM3
        self.maxKgPerM3 = maxKgPerM3
        self.note = note
    }
}

public enum MaterialMasterCatalog {
    /// Default representative densities from Requirements v2.0 Section 6.3 (kg/m³).
    public static let materialEntries: [MaterialDensityEntry] = [
        MaterialDensityEntry(
            id: "carbon_steel_ss400",
            materialClass: .carbonSteel,
            grade: "SS400 / S45C",
            displayNameJa: "鉄・炭素鋼（SS400等）",
            densityKgPerM3: 7850.0
        ),
        MaterialDensityEntry(
            id: "stainless_sus304",
            materialClass: .stainless,
            grade: "SUS304",
            displayNameJa: "ステンレス（SUS304）",
            densityKgPerM3: 7930.0
        ),
        MaterialDensityEntry(
            id: "stainless_sus316",
            materialClass: .stainless,
            grade: "SUS316",
            displayNameJa: "ステンレス（SUS316）",
            densityKgPerM3: 7980.0
        ),
        MaterialDensityEntry(
            id: "stainless_sus430",
            materialClass: .stainless,
            grade: "SUS430",
            displayNameJa: "ステンレス（SUS430）",
            densityKgPerM3: 7700.0
        ),
        MaterialDensityEntry(
            id: "aluminum_standard",
            materialClass: .aluminum,
            grade: "A1050 / A5052 / A6061",
            displayNameJa: "アルミニウム（A5052/A6061等）",
            densityKgPerM3: 2700.0
        ),
        MaterialDensityEntry(
            id: "copper_c1100",
            materialClass: .copper,
            grade: "C1100 / C1020",
            displayNameJa: "銅（C1100/C1020）",
            densityKgPerM3: 8960.0
        ),
        MaterialDensityEntry(
            id: "brass_c2600",
            materialClass: .brass,
            grade: "C2600 / C2801",
            displayNameJa: "真鍮（C2600/C2801）",
            densityKgPerM3: 8500.0
        ),
        MaterialDensityEntry(
            id: "titanium_cp",
            materialClass: .titanium,
            grade: "純チタン / Ti-6Al-4V",
            displayNameJa: "チタン（純チタン等）",
            densityKgPerM3: 4510.0
        )
    ]

    public static let standardPlateThicknessesMM: [Double] = [
        1.6, 2.3, 3.2, 4.5, 6.0, 9.0, 10.0, 12.0, 16.0, 19.0, 22.0, 25.0, 32.0
    ]

    public static let sectionSteelStandards: [SectionSteelStandard] = [
        SectionSteelStandard(id: "H100x100", designation: "H-100×100×6×8", categoryJa: "H形鋼", unitWeightKgPerM: 16.9, heightMM: 100, widthMM: 100),
        SectionSteelStandard(id: "H125x125", designation: "H-125×125×6.5×9", categoryJa: "H形鋼", unitWeightKgPerM: 23.6, heightMM: 125, widthMM: 125),
        SectionSteelStandard(id: "H150x150", designation: "H-150×150×7×10", categoryJa: "H形鋼", unitWeightKgPerM: 31.1, heightMM: 150, widthMM: 150),
        SectionSteelStandard(id: "H200x200", designation: "H-200×200×8×12", categoryJa: "H形鋼", unitWeightKgPerM: 49.9, heightMM: 200, widthMM: 200),
        SectionSteelStandard(id: "H250x250", designation: "H-250×250×9×14", categoryJa: "H形鋼", unitWeightKgPerM: 71.8, heightMM: 250, widthMM: 250),
        SectionSteelStandard(id: "H300x300", designation: "H-300×300×10×15", categoryJa: "H形鋼", unitWeightKgPerM: 93.0, heightMM: 300, widthMM: 300),
        SectionSteelStandard(id: "L50x50x6", designation: "L-50×50×6", categoryJa: "等辺山形鋼", unitWeightKgPerM: 4.43, heightMM: 50, widthMM: 50),
        SectionSteelStandard(id: "C100x50", designation: "C-100×50×5×7.5", categoryJa: "溝形鋼", unitWeightKgPerM: 9.36, heightMM: 100, widthMM: 50)
    ]

    public static let scrapBulkDensityPresets: [ScrapBulkDensityPreset] = [
        ScrapBulkDensityPreset(id: "steel_heavy", nameJa: "鉄スクラップ（重厚・端材）", minKgPerM3: 1200, maxKgPerM3: 2400, note: "空隙率により大きく変動"),
        ScrapBulkDensityPreset(id: "steel_light", nameJa: "鉄スクラップ（薄板・切粉）", minKgPerM3: 400, maxKgPerM3: 1100, note: "堆積状態に依存"),
        ScrapBulkDensityPreset(id: "aluminum_scrap", nameJa: "アルミスクラップ（混載）", minKgPerM3: 300, maxKgPerM3: 900, note: "形状・圧縮度により変動"),
        ScrapBulkDensityPreset(id: "copper_scrap", nameJa: "銅・真鍮スクラップ", minKgPerM3: 1500, maxKgPerM3: 3200, note: "代表探索範囲")
    ]

    public static func defaultDensityKgPerM3(for materialClass: MaterialClass) -> Double? {
        switch materialClass {
        case .carbonSteel: return 7850.0
        case .stainless: return 7930.0
        case .aluminum: return 2700.0
        case .copper: return 8960.0
        case .brass: return 8500.0
        case .titanium: return 4510.0
        case .nonMetal, .unknown: return nil
        }
    }

    public static func entry(forId id: String) -> MaterialDensityEntry? {
        materialEntries.first { $0.id == id }
    }

    public static func defaultEntry(for materialClass: MaterialClass) -> MaterialDensityEntry? {
        materialEntries.first { $0.materialClass == materialClass }
    }
}

// MARK: - Material Label OCR Candidate Extraction (QTY-15)

public struct MaterialLabelOCRCandidate: Codable, Equatable, Sendable {
    public let rawText: String
    public let materialClassCandidate: MaterialClass?
    public let gradeCandidate: String?
    public let thicknessMMCandidate: Double?
    public let materialNumberCandidate: String?
    public let sectionDesignationCandidate: String?

    public init(
        rawText: String,
        materialClassCandidate: MaterialClass? = nil,
        gradeCandidate: String? = nil,
        thicknessMMCandidate: Double? = nil,
        materialNumberCandidate: String? = nil,
        sectionDesignationCandidate: String? = nil
    ) {
        self.rawText = rawText
        self.materialClassCandidate = materialClassCandidate
        self.gradeCandidate = gradeCandidate
        self.thicknessMMCandidate = thicknessMMCandidate
        self.materialNumberCandidate = materialNumberCandidate
        self.sectionDesignationCandidate = sectionDesignationCandidate
    }
}

/// Deterministic parser that extracts candidate grade, thickness, section designation,
/// and material/lot numbers from OCR text. All outputs are candidates requiring user confirmation (QTY-15).
public struct MaterialLabelOCRParser: Sendable {
    public init() {}

    public func parse(text: String) -> MaterialLabelOCRCandidate {
        let normalized = text
            .replacingOccurrences(of: "×", with: "x")
            .replacingOccurrences(of: "Ｘ", with: "X")
            .replacingOccurrences(of: "ｔ", with: "t")
            .replacingOccurrences(of: "Ｔ", with: "T")

        let (materialClass, grade) = detectGrade(in: normalized)
        let thickness = detectThicknessMM(in: normalized)
        let materialNumber = detectMaterialNumber(in: normalized)
        let section = detectSectionDesignation(in: normalized)

        return MaterialLabelOCRCandidate(
            rawText: text,
            materialClassCandidate: materialClass,
            gradeCandidate: grade,
            thicknessMMCandidate: thickness,
            materialNumberCandidate: materialNumber,
            sectionDesignationCandidate: section
        )
    }

    private func detectGrade(in text: String) -> (MaterialClass?, String?) {
        let patterns: [(String, MaterialClass)] = [
            (#"\b(SS400|SS490|SM400[ABC]?|SM490[ABC]?|S45C|SPCC|SPHC)\b"#, .carbonSteel),
            (#"\b(SUS304L?|SUS316L?|SUS430|SUS310S?)\b"#, .stainless),
            (#"\b(A1050|A1100|A5052|A6061|A6063|A7075)\b"#, .aluminum),
            (#"\b(C1100|C1020|C1220)\b"#, .copper),
            (#"\b(C2600|C2680|C2801|C3604)\b"#, .brass),
            (#"\b(Ti-6Al-4V|TP270|TP340|TB340)\b"#, .titanium)
        ]
        for (pattern, materialClass) in patterns {
            if let match = firstMatch(pattern: pattern, in: text, caseInsensitive: true) {
                return (materialClass, match.uppercased())
            }
        }
        return (nil, nil)
    }

    private func detectThicknessMM(in text: String) -> Double? {
        let patterns = [
            #"(?:^|[\s/,:;(])(?:t|T|PL|板厚)\s*[=:]?\s*(\d{1,3}(?:\.\d{1,2})?)\s*(?:mm|MM)?"#,
            #"(\d{1,3}(?:\.\d{1,2})?)\s*(?:mm|MM)\s*(?:t|T|厚)"#
        ]
        for pattern in patterns {
            if let captured = firstCaptureGroup(pattern: pattern, in: text),
               let value = Double(captured), value > 0, value <= 300 {
                return value
            }
        }
        return nil
    }

    private func detectMaterialNumber(in text: String) -> String? {
        let patterns = [
            #"(?:LOT|Lot|HEAT|Heat|NO\.?|No\.?|材料番号|管理番号)\s*[:#：]?\s*([A-Za-z0-9][A-Za-z0-9\-_]{2,24})"#
        ]
        for pattern in patterns {
            if let captured = firstCaptureGroup(pattern: pattern, in: text) {
                return captured
            }
        }
        return nil
    }

    private func detectSectionDesignation(in text: String) -> String? {
        let pattern = #"\b([HLC]-?\d{2,3}\s*[xX]\s*\d{2,3}(?:\s*[xX]\s*\d{1,2}(?:\.\d)?){1,2})\b"#
        return firstMatch(pattern: pattern, in: text, caseInsensitive: true)?
            .replacingOccurrences(of: " ", with: "")
            .uppercased()
    }

    private func firstMatch(pattern: String, in text: String, caseInsensitive: Bool) -> String? {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              let swiftRange = Range(match.range, in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }

    private func firstCaptureGroup(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let swiftRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }
}
