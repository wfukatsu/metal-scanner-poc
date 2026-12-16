import Foundation

// MARK: - Top-Level Scanner Modes (Req 2.1, COM-01..COM-05)

public enum ScannerMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case identify
    case measure
    case reuse

    public var id: String { rawValue }

    public var displayNameJa: String {
        switch self {
        case .identify: return "材質識別"
        case .measure: return "残量計測"
        case .reuse: return "再利用判定"
        }
    }

    public var shortTitleJa: String {
        switch self {
        case .identify: return "材質識別"
        case .measure: return "残量計測"
        case .reuse: return "再利用"
        }
    }

    public var priorityLabel: String {
        switch self {
        case .identify: return "P0"
        case .measure: return "P0〜P1"
        case .reuse: return "P2"
        }
    }

    public var systemImage: String {
        switch self {
        case .identify: return "camera.viewfinder"
        case .measure: return "ruler"
        case .reuse: return "square.grid.2x2"
        }
    }

    public var summaryJa: String {
        switch self {
        case .identify:
            return "通常光・フラッシュ撮影と磁気情報から材質候補を一次推定し、外部AIと比較します。"
        case .measure:
            return "基準スケールと輪郭・規格情報から鋼板・形鋼・パイプ・コイル等の残存面積・長さ・重量を推定します。"
        case .reuse:
            return "保存済み端材とCAD 2D部材形状を照合し、切出し配置候補と利用率を提示します。"
        }
    }
}

public enum ModeAvailability: Equatable, Sendable {
    case available
    case experimental(badge: String, note: String)
    case unavailable(reason: String)

    public var isUsable: Bool {
        switch self {
        case .available, .experimental:
            return true
        case .unavailable:
            return false
        }
    }
}

// MARK: - Manual Correction Audit (COM-06)

public enum ConfirmationState: String, Codable, Equatable, Sendable {
    case candidate
    case confirmed
    case unknown

    public var displayNameJa: String {
        switch self {
        case .candidate: return "候補（未確認）"
        case .confirmed: return "確認済み"
        case .unknown: return "不明"
        }
    }
}

public struct ManualCorrectionEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let field: String
    public let previousValue: String?
    public let newValue: String?
    public let statusAfter: ConfirmationState
    public let reason: String?
    public let timestamp: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        field: String,
        previousValue: String?,
        newValue: String?,
        statusAfter: ConfirmationState = .confirmed,
        reason: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.field = field
        self.previousValue = previousValue
        self.newValue = newValue
        self.statusAfter = statusAfter
        self.reason = reason
        self.timestamp = timestamp
    }

    enum CodingKeys: String, CodingKey {
        case id
        case field
        case previousValue = "previous_value"
        case newValue = "new_value"
        case statusAfter = "status_after"
        case reason
        case timestamp
    }
}

// MARK: - Explicit Material Handoff Between Modes (COM-05)

public enum MaterialHandoffError: Error, Equatable, Sendable {
    case unconfirmedMaterial
    case unknownMaterialNotAllowed
}

/// Explicitly user-confirmed material information handed off from Identify -> Measure mode,
/// preserving traceability to the originating scan ID (COM-05).
public struct MaterialHandoffPayload: Codable, Equatable, Sendable {
    public let sourceScanId: String
    public let materialClass: MaterialClass
    public let grade: String?
    public let densityKgPerM3: Double?
    public let confirmationStatus: ConfirmationState
    public let note: String?
    public let handedOffAt: Date

    public init(
        sourceScanId: String,
        materialClass: MaterialClass,
        grade: String? = nil,
        densityKgPerM3: Double? = nil,
        confirmationStatus: ConfirmationState = .confirmed,
        note: String? = nil,
        handedOffAt: Date = Date()
    ) throws {
        guard confirmationStatus == .confirmed else {
            throw MaterialHandoffError.unconfirmedMaterial
        }
        guard materialClass != .unknown else {
            throw MaterialHandoffError.unknownMaterialNotAllowed
        }
        self.sourceScanId = sourceScanId
        self.materialClass = materialClass
        self.grade = grade
        self.densityKgPerM3 = densityKgPerM3 ?? MaterialMasterCatalog.defaultDensityKgPerM3(for: materialClass)
        self.confirmationStatus = confirmationStatus
        self.note = note
        self.handedOffAt = handedOffAt
    }

    /// Creates a handoff payload only when the user has explicitly confirmed a concrete material class.
    public static func fromConfirmedIdentifyScan(
        _ scan: ScanRecord,
        confirmedClass: MaterialClass? = nil,
        grade: String? = nil,
        note: String? = nil,
        at date: Date = Date()
    ) throws -> MaterialHandoffPayload {
        let resolvedClass: MaterialClass
        if let explicit = confirmedClass {
            resolvedClass = explicit
        } else if scan.groundTruth.status == .confirmed, let gt = scan.groundTruth.materialClass {
            resolvedClass = gt
        } else {
            throw MaterialHandoffError.unconfirmedMaterial
        }
        return try MaterialHandoffPayload(
            sourceScanId: scan.scanId,
            materialClass: resolvedClass,
            grade: grade,
            confirmationStatus: .confirmed,
            note: note ?? scan.groundTruth.note,
            handedOffAt: date
        )
    }

    enum CodingKeys: String, CodingKey {
        case sourceScanId = "source_scan_id"
        case materialClass = "material_class"
        case grade
        case densityKgPerM3 = "density_kg_m3"
        case confirmationStatus = "confirmation_status"
        case note
        case handedOffAt = "handed_off_at"
    }
}

// MARK: - Mode Switch & Unsaved Changes State Machine (COM-01, COM-04, AT-02, AT-06)

public enum ModeSwitchOutcome: Equatable, Sendable {
    case alreadyActive(ScannerMode)
    case switched(to: ScannerMode, resetExternalConsent: Bool)
    case requiresDiscardConfirmation(pendingMode: ScannerMode)
    case blockedUnavailable(mode: ScannerMode, reason: String)
}

public struct AppModeState: Equatable, Sendable {
    public var activeMode: ScannerMode
    public var pendingModeSwitch: ScannerMode?
    public var hasUnsavedIdentifyChanges: Bool
    public var hasUnsavedMeasureChanges: Bool
    public var hasUnsavedReuseChanges: Bool
    public var handedOffMaterial: MaterialHandoffPayload?
    public var modeAvailability: [ScannerMode: ModeAvailability]

    public init(
        activeMode: ScannerMode = .identify,
        pendingModeSwitch: ScannerMode? = nil,
        hasUnsavedIdentifyChanges: Bool = false,
        hasUnsavedMeasureChanges: Bool = false,
        hasUnsavedReuseChanges: Bool = false,
        handedOffMaterial: MaterialHandoffPayload? = nil,
        modeAvailability: [ScannerMode: ModeAvailability] = AppModeState.defaultAvailability
    ) {
        self.activeMode = activeMode
        self.pendingModeSwitch = pendingModeSwitch
        self.hasUnsavedIdentifyChanges = hasUnsavedIdentifyChanges
        self.hasUnsavedMeasureChanges = hasUnsavedMeasureChanges
        self.hasUnsavedReuseChanges = hasUnsavedReuseChanges
        self.handedOffMaterial = handedOffMaterial
        self.modeAvailability = modeAvailability
    }

    public static let defaultAvailability: [ScannerMode: ModeAvailability] = [
        .identify: .available,
        .measure: .available,
        .reuse: .experimental(
            badge: "P2 試作",
            note: "保存済み端材とCAD 2D輪郭から配置候補を探索します。サンプル数値は表示せず、現物確認が必要です。"
        )
    ]

    public var activeModeHasUnsavedChanges: Bool {
        switch activeMode {
        case .identify: return hasUnsavedIdentifyChanges
        case .measure: return hasUnsavedMeasureChanges
        case .reuse: return hasUnsavedReuseChanges
        }
    }

    public func availability(for mode: ScannerMode) -> ModeAvailability {
        modeAvailability[mode] ?? .unavailable(reason: "このモードは現在準備中です。")
    }
}

public struct AppModeRouter: Sendable {
    public init() {}

    /// Attempts to switch modes. Enforces availability checks (COM-01), unsaved change confirmation
    /// (COM-04, AT-02), and resets external AI consent whenever switching away (FR-11, AT-06).
    public func requestSwitch(
        to targetMode: ScannerMode,
        modeState: inout AppModeState,
        identifySession: inout ScanSessionState
    ) -> ModeSwitchOutcome {
        if modeState.activeMode == targetMode {
            modeState.pendingModeSwitch = nil
            return .alreadyActive(targetMode)
        }

        if case .unavailable(let reason) = modeState.availability(for: targetMode) {
            modeState.pendingModeSwitch = nil
            return .blockedUnavailable(mode: targetMode, reason: reason)
        }

        if modeState.activeModeHasUnsavedChanges {
            modeState.pendingModeSwitch = targetMode
            return .requiresDiscardConfirmation(pendingMode: targetMode)
        }

        return performSwitch(to: targetMode, modeState: &modeState, identifySession: &identifySession)
    }

    /// Confirms discarding unsaved work in the active mode and completes the pending mode switch.
    public func confirmDiscardAndSwitch(
        modeState: inout AppModeState,
        identifySession: inout ScanSessionState
    ) -> ModeSwitchOutcome? {
        guard let targetMode = modeState.pendingModeSwitch else { return nil }
        switch modeState.activeMode {
        case .identify:
            modeState.hasUnsavedIdentifyChanges = false
            identifySession.currentScan = nil
            identifySession.externalAIConsentGranted = false
            identifySession.isAnalyzingExternally = false
            identifySession.lastErrorMessage = nil
        case .measure:
            modeState.hasUnsavedMeasureChanges = false
        case .reuse:
            modeState.hasUnsavedReuseChanges = false
        }
        modeState.pendingModeSwitch = nil
        return performSwitch(to: targetMode, modeState: &modeState, identifySession: &identifySession)
    }

    public func cancelPendingSwitch(modeState: inout AppModeState) {
        modeState.pendingModeSwitch = nil
    }

    /// Explicitly hands off confirmed material from Identify mode to Measure mode (COM-05).
    public func handoffConfirmedMaterial(
        _ payload: MaterialHandoffPayload,
        modeState: inout AppModeState,
        identifySession: inout ScanSessionState
    ) -> ModeSwitchOutcome {
        modeState.handedOffMaterial = payload
        modeState.hasUnsavedIdentifyChanges = false
        return performSwitch(to: .measure, modeState: &modeState, identifySession: &identifySession)
    }

    private func performSwitch(
        to targetMode: ScannerMode,
        modeState: inout AppModeState,
        identifySession: inout ScanSessionState
    ) -> ModeSwitchOutcome {
        let hadConsent = identifySession.externalAIConsentGranted
        // Always reset external AI consent when switching modes (FR-11, COM-04, AT-06).
        identifySession.externalAIConsentGranted = false
        identifySession.isAnalyzingExternally = false
        modeState.activeMode = targetMode
        modeState.pendingModeSwitch = nil
        return .switched(to: targetMode, resetExternalConsent: hadConsent)
    }
}
