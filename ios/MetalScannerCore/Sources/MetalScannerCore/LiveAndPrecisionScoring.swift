import Foundation

// MARK: - Live Preview & Flash Precision Refinement Models

public struct ScoredMaterialCandidate: Codable, Equatable, Sendable, Identifiable {
    public let materialClass: MaterialClass
    /// Uncalibrated model/heuristic score in `[0.0, 1.0]` (NOT a calibrated statistical probability).
    public let score: Double

    public var id: String { materialClass.rawValue }

    public init(materialClass: MaterialClass, score: Double) {
        self.materialClass = materialClass
        self.score = min(1.0, max(0.0, score.isFinite ? score : 0.0))
    }

    enum CodingKeys: String, CodingKey {
        case materialClass = "material_class"
        case score
    }
}

public enum LiveEstimateSource: String, Codable, Equatable, Sendable {
    case coreMLNPU = "coreml_npu"
    case opticalHeuristic = "optical_heuristic"

    public var displayNameJa: String {
        switch self {
        case .coreMLNPU:
            return "NPU / Core ML（通常光ライブ）"
        case .opticalHeuristic:
            return "光学ライブ推定（通常光）"
        }
    }
}

public struct LivePreviewEstimate: Codable, Equatable, Sendable {
    public let predictedClass: MaterialClass
    /// Uncalibrated confidence/match score in `[0.0, 1.0]`.
    public let score: Double
    public let topCandidates: [ScoredMaterialCandidate]
    public let source: LiveEstimateSource
    public let inferenceDurationMs: Double
    public let hintText: String
    public let timestamp: Date

    public init(
        predictedClass: MaterialClass,
        score: Double,
        topCandidates: [ScoredMaterialCandidate],
        source: LiveEstimateSource,
        inferenceDurationMs: Double,
        hintText: String,
        timestamp: Date = Date()
    ) {
        self.predictedClass = predictedClass
        self.score = min(1.0, max(0.0, score.isFinite ? score : 0.0))
        self.topCandidates = topCandidates
        self.source = source
        self.inferenceDurationMs = inferenceDurationMs
        self.hintText = hintText
        self.timestamp = timestamp
    }

    enum CodingKeys: String, CodingKey {
        case predictedClass = "predicted_class"
        case score
        case topCandidates = "top_candidates"
        case source
        case inferenceDurationMs = "inference_duration_ms"
        case hintText = "hint_text"
        case timestamp
    }
}

public struct PrecisionRefinementResult: Codable, Equatable, Sendable {
    public let predictedClass: MaterialClass
    /// Uncalibrated combined score in `[0.0, 1.0]` after flash + sensor refinement.
    public let score: Double
    public let topCandidates: [ScoredMaterialCandidate]
    public let flashFired: Bool
    public let usedCoreMLNPU: Bool
    public let usedMagneticField: Bool
    public let liveEstimateBeforeFlash: LivePreviewEstimate?
    public let refinementNotes: [String]

    public init(
        predictedClass: MaterialClass,
        score: Double,
        topCandidates: [ScoredMaterialCandidate],
        flashFired: Bool,
        usedCoreMLNPU: Bool,
        usedMagneticField: Bool,
        liveEstimateBeforeFlash: LivePreviewEstimate? = nil,
        refinementNotes: [String] = []
    ) {
        self.predictedClass = predictedClass
        self.score = min(1.0, max(0.0, score.isFinite ? score : 0.0))
        self.topCandidates = topCandidates
        self.flashFired = flashFired
        self.usedCoreMLNPU = usedCoreMLNPU
        self.usedMagneticField = usedMagneticField
        self.liveEstimateBeforeFlash = liveEstimateBeforeFlash
        self.refinementNotes = refinementNotes
    }

    enum CodingKeys: String, CodingKey {
        case predictedClass = "predicted_class"
        case score
        case topCandidates = "top_candidates"
        case flashFired = "flash_fired"
        case usedCoreMLNPU = "used_coreml_npu"
        case usedMagneticField = "used_magnetic_field"
        case liveEstimateBeforeFlash = "live_estimate_before_flash"
        case refinementNotes = "refinement_notes"
    }
}

// MARK: - Live Heuristic & NPU Score Evaluator

/// Evaluates a single ambient ROI frame for real-time live preview display.
/// Works immediately offline even before Core ML training, and upgrades automatically
/// to NPU Core ML scores once the user has trained the on-device model.
public struct LivePreviewEvaluator: Sendable {
    public init() {}

    /// Builds a live preview estimate from Core ML (NPU) softmax scores on an ambient-only frame.
    public func evaluateFromCoreMLScores(
        classScores: [String: Double],
        ambientStats: ImageROIStats,
        inferenceDurationMs: Double,
        minConfidentScore: Double = 0.50,
        minMargin: Double = 0.10
    ) -> LivePreviewEstimate {
        if ambientStats.clippedWhiteRatio >= 0.45 {
            return LivePreviewEstimate(
                predictedClass: .unknown,
                score: 0.0,
                topCandidates: topCandidates(from: classScores, limit: 3),
                source: .coreMLNPU,
                inferenceDurationMs: inferenceDurationMs,
                hintText: "白飛びが多すぎます。角度を少し傾けて反射を避けてください。"
            )
        }
        if ambientStats.meanLuminance < 0.07 {
            return LivePreviewEstimate(
                predictedClass: .unknown,
                score: 0.0,
                topCandidates: topCandidates(from: classScores, limit: 3),
                source: .coreMLNPU,
                inferenceDurationMs: inferenceDurationMs,
                hintText: "光量不足です。スキャンを押してフラッシュ撮影すると精度が上がります。"
            )
        }

        let ranked = topCandidates(from: classScores, limit: 3)
        guard let best = ranked.first else {
            return LivePreviewEstimate(
                predictedClass: .unknown,
                score: 0.0,
                topCandidates: [],
                source: .coreMLNPU,
                inferenceDurationMs: inferenceDurationMs,
                hintText: "スコア取得不可。スキャン実行をお試しください。"
            )
        }

        let second = ranked.count > 1 ? ranked[1].score : 0.0
        let margin = best.score - second

        if best.score < minConfidentScore || margin < minMargin {
            return LivePreviewEstimate(
                predictedClass: .unknown,
                score: best.score,
                topCandidates: ranked,
                source: .coreMLNPU,
                inferenceDurationMs: inferenceDurationMs,
                hintText: "候補が近接中（最上位: \(best.materialClass.displayNameJa)）— スキャン実行（フラッシュ）で高精度化できます。"
            )
        }

        return LivePreviewEstimate(
            predictedClass: best.materialClass,
            score: best.score,
            topCandidates: ranked,
            source: .coreMLNPU,
            inferenceDurationMs: inferenceDurationMs,
            hintText: "通常光 NPU ライブ推定中 — スキャンを押すとフラッシュ＋磁気でさらに高精度判定します。"
        )
    }

    /// Deterministic optical heuristic scorer used when the Core ML model is not yet trained.
    /// Produces transparent appearance match scores while respecting FR-06 (never forcing silvery metals).
    public func evaluateOpticalHeuristic(
        ambientStats: ImageROIStats,
        inferenceDurationMs: Double
    ) -> LivePreviewEstimate {
        let r = ambientStats.rgb.meanR
        let g = ambientStats.rgb.meanG
        let b = ambientStats.rgb.meanB
        let sat = ambientStats.meanSaturation
        let lum = ambientStats.meanLuminance

        if ambientStats.clippedWhiteRatio >= 0.40 {
            return LivePreviewEstimate(
                predictedClass: .unknown,
                score: 0.0,
                topCandidates: [],
                source: .opticalHeuristic,
                inferenceDurationMs: inferenceDurationMs,
                hintText: "正反射による白飛びを検出。少し傾けるかスキャンを実行してください。"
            )
        }
        if lum < 0.08 {
            return LivePreviewEstimate(
                predictedClass: .unknown,
                score: 0.0,
                topCandidates: [],
                source: .opticalHeuristic,
                inferenceDurationMs: inferenceDurationMs,
                hintText: "暗すぎます。スキャンを押してフラッシュ撮影すると判定できます。"
            )
        }

        // Compute normalized appearance scores (sum <= 1.0)
        // Copper: reddish-orange warm hue (r > g > b, r-g noticeable)
        let copperHueFit = clamp01((r - g) / 0.14) * clamp01((r - b) / 0.24) * clamp01((sat - 0.14) / 0.22) * (r > g && g >= b - 0.03 ? 1.0 : 0.0)
        // Brass: golden-yellow hue (r and g both elevated over b, r-g moderate)
        let rgDiff = abs(r - g)
        let brassHueFit = clamp01(((r + g) * 0.5 - b) / 0.22) * clamp01(1.0 - rgDiff / 0.18) * clamp01((sat - 0.14) / 0.22) * (r >= g - 0.04 && g > b + 0.05 ? 1.0 : 0.0)
        // Cool / non-metal colored surface (e.g. blue/green/purple plastic or coated)
        let coolNonMetalFit = (b > r + 0.06 || g > r + 0.06) ? clamp01((sat - 0.20) / 0.25) : 0.0
        // Silvery / neutral metallic group (low saturation, mid-high luminance)
        let silveryFit = clamp01((0.20 - sat) / 0.18) * clamp01((lum - 0.18) / 0.35)

        // Check copper / brass / non-metal first
        if copperHueFit >= 0.38 && copperHueFit >= brassHueFit {
            let score = min(0.82, 0.45 + copperHueFit * 0.37)
            let brassSecond = min(0.35, brassHueFit * 0.40)
            let candidates = [
                ScoredMaterialCandidate(materialClass: .copper, score: score),
                ScoredMaterialCandidate(materialClass: .brass, score: max(0.05, brassSecond)),
                ScoredMaterialCandidate(materialClass: .nonMetal, score: max(0.03, 1.0 - score - max(0.05, brassSecond)))
            ].sorted { $0.score > $1.score }
            return LivePreviewEstimate(
                predictedClass: .copper,
                score: score,
                topCandidates: candidates,
                source: .opticalHeuristic,
                inferenceDurationMs: inferenceDurationMs,
                hintText: "赤銅系の色相を検出 — スキャン（フラッシュ）で照明色かぶりを除外し精度向上します。"
            )
        }

        if brassHueFit >= 0.38 {
            let score = min(0.80, 0.45 + brassHueFit * 0.35)
            let copperSecond = min(0.35, copperHueFit * 0.40)
            let candidates = [
                ScoredMaterialCandidate(materialClass: .brass, score: score),
                ScoredMaterialCandidate(materialClass: .copper, score: max(0.05, copperSecond)),
                ScoredMaterialCandidate(materialClass: .nonMetal, score: max(0.03, 1.0 - score - max(0.05, copperSecond)))
            ].sorted { $0.score > $1.score }
            return LivePreviewEstimate(
                predictedClass: .brass,
                score: score,
                topCandidates: candidates,
                source: .opticalHeuristic,
                inferenceDurationMs: inferenceDurationMs,
                hintText: "黄銅（真鍮）系の色相を検出 — スキャン（フラッシュ）でさらに高精度判定します。"
            )
        }

        if coolNonMetalFit >= 0.45 {
            let score = min(0.76, 0.42 + coolNonMetalFit * 0.34)
            let candidates = [
                ScoredMaterialCandidate(materialClass: .nonMetal, score: score),
                ScoredMaterialCandidate(materialClass: .unknown, score: max(0.05, 1.0 - score))
            ]
            return LivePreviewEstimate(
                predictedClass: .nonMetal,
                score: score,
                topCandidates: candidates,
                source: .opticalHeuristic,
                inferenceDurationMs: inferenceDurationMs,
                hintText: "非金属または塗装面の可能性 — スキャン（フラッシュ）で反射特性を確認します。"
            )
        }

        if silveryFit >= 0.45 {
            // Respect FR-06: never force-guess a single silvery metal from ambient RGB alone.
            // Present balanced silvery candidate scores and invite flash+magnetic scan or NPU training.
            let perClass = round2(min(0.28, 0.18 + silveryFit * 0.10))
            let candidates = [
                ScoredMaterialCandidate(materialClass: .stainless, score: perClass),
                ScoredMaterialCandidate(materialClass: .aluminum, score: max(0.10, perClass - 0.02)),
                ScoredMaterialCandidate(materialClass: .carbonSteel, score: max(0.10, perClass - 0.04))
            ]
            return LivePreviewEstimate(
                predictedClass: .unknown,
                score: silveryFit * 0.45,
                topCandidates: candidates,
                source: .opticalHeuristic,
                inferenceDurationMs: inferenceDurationMs,
                hintText: "銀色金属系を検出（通常光のみでは識別困難）— スキャン（フラッシュ＋磁気）や NPU 学習で高精度化します。"
            )
        }

        return LivePreviewEstimate(
            predictedClass: .unknown,
            score: 0.20,
            topCandidates: [ScoredMaterialCandidate(materialClass: .unknown, score: 0.20)],
            source: .opticalHeuristic,
            inferenceDurationMs: inferenceDurationMs,
            hintText: "特徴が不十分です。中央ROIに試料を合わせ、スキャン（フラッシュ）を実行してください。"
        )
    }

    private func topCandidates(from scores: [String: Double], limit: Int) -> [ScoredMaterialCandidate] {
        scores.compactMap { key, val -> ScoredMaterialCandidate? in
            guard let mat = MaterialClass(rawValue: key), mat != .unknown, val.isFinite else {
                return nil
            }
            return ScoredMaterialCandidate(materialClass: mat, score: val)
        }
        .sorted { $0.score > $1.score }
        .prefix(limit)
        .map { $0 }
    }

    private func clamp01(_ x: Double) -> Double {
        min(1.0, max(0.0, x))
    }

    private func round2(_ x: Double) -> Double {
        (x * 100.0).rounded() / 100.0
    }
}

// MARK: - Temporal Score Smoother for Live HUD

/// Smooths live frame-by-frame class scores with an exponential moving average (EMA)
/// so the real-time HUD stays stable and readable while moving the iPhone.
public struct LiveScoreSmoother: Sendable {
    private let alpha: Double
    private var smoothedScores: [String: Double] = [:]

    public init(alpha: Double = 0.45) {
        self.alpha = min(1.0, max(0.05, alpha))
    }

    public mutating func reset() {
        smoothedScores.removeAll()
    }

    public mutating func update(with rawScores: [String: Double]) -> [String: Double] {
        if smoothedScores.isEmpty {
            smoothedScores = rawScores
            return smoothedScores
        }
        var next: [String: Double] = [:]
        let allKeys = Set(smoothedScores.keys).union(rawScores.keys)
        for key in allKeys {
            let prev = smoothedScores[key] ?? 0.0
            let curr = rawScores[key] ?? 0.0
            next[key] = alpha * curr + (1.0 - alpha) * prev
        }
        smoothedScores = next
        return next
    }
}

// MARK: - Flash + Magnetic Precision Refinement Engine

/// Refines material classification when the user presses "Scan", combining:
/// 1. Dual-illumination Core ML (NPU) scores (ambient + flash FeaturePrints + sensor features) when trained,
///    OR optical ambient+flash consistency scores when untrained,
/// 2. Flash response stability (specular luminance delta & chroma consistency across ambient vs flash),
/// 3. Soft magnetic susceptibility prior (when magnetic delta is available; never forces a class alone per FR-05).
public struct PrecisionRefinementEngine: Sendable {
    public init() {}

    public func refine(
        features: FeatureSet,
        captureConditions: CaptureConditions,
        localResult: LocalEstimationResult,
        coreMLResult: OnDeviceMLResult?,
        liveEstimateBeforeFlash: LivePreviewEstimate?
    ) -> PrecisionRefinementResult {
        let flashFired = captureConditions.flashFired
        let magDelta = features.magneticField.deltaMicroTesla
        let usedMagnetic = magDelta != nil
        let usedCoreML = (coreMLResult?.status == .predicted) && !(coreMLResult?.classScores.isEmpty ?? true)

        var notes: [String] = []
        var scores: [MaterialClass: Double] = [:]
        for mat in MaterialClass.groundTruthSelectableCases {
            scores[mat] = 0.0
        }

        if usedCoreML, let ml = coreMLResult {
            for (key, val) in ml.classScores {
                if let mat = MaterialClass(rawValue: key), mat != .unknown, val.isFinite {
                    scores[mat] = max(0.0, val)
                }
            }
            notes.append(
                flashFired
                    ? "通常光＋フラッシュの 2 画像から抽出した NPU 特徴（1,552次元）で Core ML 推論を実行しました。"
                    : "フラッシュ未発光のため通常光ベースの NPU 特徴で Core ML 推論を実行しました。"
            )
        } else {
            // Seed from optical dual-frame consistency (ambient + flash)
            let ambientEval = LivePreviewEvaluator().evaluateOpticalHeuristic(
                ambientStats: features.ambient,
                inferenceDurationMs: 0
            )
            let flashEval = LivePreviewEvaluator().evaluateOpticalHeuristic(
                ambientStats: features.flash,
                inferenceDurationMs: 0
            )
            for c in ambientEval.topCandidates where c.materialClass != .unknown {
                scores[c.materialClass, default: 0.0] += c.score * 0.45
            }
            for c in flashEval.topCandidates where c.materialClass != .unknown {
                scores[c.materialClass, default: 0.0] += c.score * 0.55
            }
            if localResult.predictedClass != .unknown {
                scores[localResult.predictedClass, default: 0.0] += 0.25
            }
            if flashFired {
                notes.append("通常光とフラッシュ撮影の2フレーム色相・輝度の一貫性を統合しました（環境光の色かぶり影響を低減）。")
            }
        }

        // Flash reflection quality & optical consistency adjustment
        if flashFired {
            let lumDelta = features.flashDelta.luminanceDelta
            let satDelta = abs(features.flashDelta.saturationDelta)
            if features.flash.clippedWhiteRatio >= 0.45 {
                notes.append("フラッシュ画像で白飛び率が高いため（\(Int((features.flash.clippedWhiteRatio * 100).rounded()))%）、過信を防ぐためスコアを抑制しました。")
                for mat in MaterialClass.groundTruthSelectableCases {
                    scores[mat] = (scores[mat] ?? 0.0) * 0.72
                }
            } else if lumDelta > 0.04 && satDelta < 0.14 {
                notes.append(String(format: "フラッシュ照射で安定した輝度応答（輝度差 %+.3f・彩度変動 %.3f）を確認し、推定信頼度を補強しました。", lumDelta, satDelta))
                // Boost current leader slightly for stable flash confirmation
                if let leader = scores.max(by: { $0.value < $1.value }), leader.value > 0.25 {
                    scores[leader.key] = leader.value * 1.12
                }
            } else if satDelta >= 0.20 {
                notes.append(String(format: "フラッシュ前後で彩度変化が大きく（%.3f）、環境光の色かぶり影響を考慮して補正しました。", satDelta))
            }
        } else {
            notes.append("フラッシュが発光していないため、通常光ベースの一次推定にとどまります。")
        }

        // Radiometric RAW / ColorChecker / Multi-Angle BRDF refinement adjustments
        if let raw = features.rawRadiometric {
            let eta = raw.linearFlashDelta.flashContributionRatio
            if raw.usedColorCheckerCalibration {
                notes.append("ColorChecker 校正済みの線形 RAW / CIE L*a*b* 特徴を参照しました。")
            } else {
                notes.append("線形 RAW（未校正）の CIE L*a*b* 特徴を参照しました。")
            }
            if eta < 0.15 && flashFired {
                notes.append(String(format: "線形フラッシュ寄与比が低い（η=%.2f）ため、外光優勢による信頼度低下を反映しました。", eta))
                for mat in MaterialClass.groundTruthSelectableCases {
                    scores[mat] = (scores[mat] ?? 0.0) * 0.88
                }
            } else if eta >= 0.35 && raw.flashLinear.clippedRatio < 0.25 {
                notes.append(String(format: "線形フラッシュ差分が良好な S/N（η=%.2f, 飽和率 %.0f%%）を示しました。", eta, raw.flashLinear.clippedRatio * 100))
                if let leader = scores.max(by: { $0.value < $1.value }), leader.value > 0.25 {
                    scores[leader.key] = leader.value * 1.06
                }
            }
        }

        if let brdf = features.multiAngleBRDF, brdf.angleCount >= 2 {
            notes.append(
                String(
                    format: "複数角度計測（%d角度）: 鏡面減衰勾配 %.4f、角度間色度シフト ΔC=%.1f、異方性 %.2f。",
                    brdf.angleCount,
                    brdf.specularDecaySlope,
                    brdf.chromaShiftAcrossAngles,
                    brdf.meanAnisotropyIndex
                )
            )
            // Dichromatic reflection cue: large chroma shift across angles suggests dielectric / painted surface
            if brdf.chromaShiftAcrossAngles >= 14.0 {
                scores[.nonMetal] = (scores[.nonMetal] ?? 0.0) * 1.18
                notes.append("角度間で顕著な色度シフト（二色性反射の兆候）を観測したため、非金属・塗装面の事前重みを補助的に引き上げました。")
            }
        }

        // Soft magnetic susceptibility adjustment (NEVER forces a classification alone per FR-05)
        if let delta = magDelta {
            if delta >= 15.0 {
                // Ferromagnetic response supports carbon_steel / ferritic stainless over non-magnetic classes
                scores[.carbonSteel] = (scores[.carbonSteel] ?? 0.0) * 1.25
                scores[.stainless] = (scores[.stainless] ?? 0.0) * 1.10
                scores[.aluminum] = (scores[.aluminum] ?? 0.0) * 0.80
                scores[.copper] = (scores[.copper] ?? 0.0) * 0.82
                scores[.brass] = (scores[.brass] ?? 0.0) * 0.82
                scores[.titanium] = (scores[.titanium] ?? 0.0) * 0.80
                scores[.nonMetal] = (scores[.nonMetal] ?? 0.0) * 0.75
                notes.append(String(format: "顕著な磁場差（%.1f µT）を補助特徴として反映しました（強磁性候補を優遇・単独確定はしません）。", delta))
            } else if delta < 3.0 {
                notes.append(String(format: "磁場差は微弱（%.1f µT）でした（非磁性金属・オーステナイト系SUS・非金属と整合）。", delta))
            }
        }

        // Normalize into displayable 0..1 distribution if positive mass exists
        let totalMass = scores.values.reduce(0.0, +)
        var normalized: [ScoredMaterialCandidate] = []
        if totalMass > 1e-6 {
            // Preserve overall scale cap if optical-only (don't falsely inflate 0.20 -> 0.99 when untrained)
            let scaleCap = usedCoreML ? 1.0 : min(0.92, totalMass)
            normalized = scores
                .map { mat, raw in
                    ScoredMaterialCandidate(materialClass: mat, score: (raw / totalMass) * scaleCap)
                }
                .sorted { $0.score > $1.score }
        }

        let top3 = Array(normalized.prefix(3))
        guard let best = top3.first else {
            return PrecisionRefinementResult(
                predictedClass: .unknown,
                score: 0.0,
                topCandidates: [],
                flashFired: flashFired,
                usedCoreMLNPU: usedCoreML,
                usedMagneticField: usedMagnetic,
                liveEstimateBeforeFlash: liveEstimateBeforeFlash,
                refinementNotes: notes + ["十分な特徴が得られなかったため判定不能（unknown）としました。"]
            )
        }

        let second = top3.count > 1 ? top3[1].score : 0.0
        let margin = best.score - second

        // If severe white clipping or untrained silvery ambiguity -> abstain as unknown
        let severeClipping = features.ambient.clippedWhiteRatio >= 0.45 && features.flash.clippedWhiteRatio >= 0.45
        let threshold = usedCoreML ? 0.52 : 0.48
        let marginThreshold = usedCoreML ? 0.10 : 0.12

        let finalClass: MaterialClass
        if severeClipping {
            finalClass = .unknown
            notes.append("通常光・フラッシュともに白飛びが過大なため判定不能（unknown）としました。")
        } else if !usedCoreML && localResult.predictedClass == .unknown {
            // Keep FR-06 guarantee when Core ML model is untrained: never force-classify silvery metals
            finalClass = .unknown
            notes.append("NPU モデル未学習かつ銀色金属群のため単独確定を保留しました。学習モードで各金属を登録・学習すると NPU による識別が可能になります。")
        } else if best.score < threshold || margin < marginThreshold {
            finalClass = .unknown
            notes.append(String(format: "最上位候補（%@: %.0f%%）と次点の差が小さいため判定不能（unknown）としました。", best.materialClass.displayNameJa, best.score * 100))
        } else {
            finalClass = best.materialClass
        }

        return PrecisionRefinementResult(
            predictedClass: finalClass,
            score: best.score,
            topCandidates: top3,
            flashFired: flashFired,
            usedCoreMLNPU: usedCoreML,
            usedMagneticField: usedMagnetic,
            liveEstimateBeforeFlash: liveEstimateBeforeFlash,
            refinementNotes: notes
        )
    }
}
