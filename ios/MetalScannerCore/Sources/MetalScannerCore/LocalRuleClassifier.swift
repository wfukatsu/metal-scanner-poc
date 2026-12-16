import Foundation

/// Offline rule-based estimator (FR-06, NFR-01, NFR-02).
///
/// Design rules:
/// - Identifies warm metallic appearance candidates for copper (`copper`) and brass (`brass`).
/// - Explicitly refuses to guess among silvery metals (`carbon_steel`, `stainless`, `aluminum`, `titanium`),
///   returning `unknown` with explanatory rationale and candidate lists.
/// - Never classifies solely from magnetic field delta (FR-05).
/// - Guards against severe clipping and underexposure.
public struct LocalRuleClassifier: Sendable {
    public init() {}

    public func classify(features: FeatureSet) -> LocalEstimationResult {
        let start = DispatchTime.now().uptimeNanoseconds
        let decision = evaluate(features: features)
        let elapsedNs = DispatchTime.now().uptimeNanoseconds - start
        let elapsedMs = Double(elapsedNs) / 1_000_000.0

        return LocalEstimationResult(
            status: .succeeded,
            predictedClass: decision.predictedClass,
            candidateClasses: decision.candidates,
            rationale: decision.rationale,
            method: MetalScannerConstants.localAlgorithmMethod,
            algorithmVersion: MetalScannerConstants.localAlgorithmVersion,
            inferenceDurationMs: (elapsedMs * 1000.0).rounded() / 1000.0,
            disclaimer: MetalScannerConstants.disclaimerText,
            errorMessage: nil
        )
    }

    private struct Decision {
        let predictedClass: MaterialClass
        let candidates: [MaterialClass]
        let rationale: [String]
    }

    private func evaluate(features: FeatureSet) -> Decision {
        // Prefer radiometric linear RAW + CIE L*a*b* path when available
        if let raw = features.rawRadiometric, (raw.flashOnlyLab != nil || raw.ambientLab != nil) {
            return evaluateWithRadiometricLab(raw: raw, mag: features.magneticField)
        }

        let ambient = features.ambient
        let flash = features.flash
        let mag = features.magneticField
        var notes: [String] = []

        // 1. Capture quality guard: severe white clipping
        if ambient.clippedWhiteRatio >= 0.35 && flash.clippedWhiteRatio >= 0.35 {
            notes.append(
                String(
                    format: "通常光(%.0f%%)・フラッシュ(%.0f%%)ともに白飛び率が高く、外観色の信頼性が低いため判定不能とします。",
                    ambient.clippedWhiteRatio * 100,
                    flash.clippedWhiteRatio * 100
                )
            )
            return Decision(predictedClass: .unknown, candidates: [], rationale: notes)
        }

        // 2. Capture quality guard: severely underexposed
        if ambient.meanLuminance < 0.05 && flash.meanLuminance < 0.08 {
            notes.append("通常光・フラッシュともに極端に暗く、十分な外観特徴を取得できないため判定不能とします。")
            return Decision(predictedClass: .unknown, candidates: [], rationale: notes)
        }

        // 3. Choose the cleaner frame for chromaticity analysis (prefer ambient unless clipped or too dark)
        let representative: ImageROIStats
        if ambient.clippedWhiteRatio < 0.25 && ambient.meanLuminance >= 0.12 {
            representative = ambient
        } else if flash.clippedWhiteRatio < 0.35 && flash.meanLuminance >= 0.12 {
            representative = flash
            notes.append("通常光画像が暗いまたは白飛び傾向のため、フラッシュ画像のRGB統計を主に参照しました。")
        } else {
            representative = ambient
        }

        let r = representative.rgb.meanR
        let g = representative.rgb.meanG
        let b = representative.rgb.meanB
        let (hueDeg, rgbSat) = rgbToHueSaturation(r: r, g: g, b: b)
        let sat = max(representative.meanSaturation, rgbSat)

        // Check magnetic field observation (informational + anomaly guard; never classifies alone)
        let strongMagneticDelta: Double? = {
            guard mag.status == .measured, let delta = mag.deltaMicroTesla else { return nil }
            return delta >= 30.0 ? delta : nil
        }()

        // 4. Silvery / achromatic metallic region: DO NOT force classification (FR-06, AT-03)
        if sat < 0.16 {
            notes.append(
                String(
                    format: "低彩度（彩度 %.2f、輝度 %.2f、フラッシュ輝度差 %+.2f）の銀色・無彩色系外観です。",
                    sat,
                    representative.meanLuminance,
                    features.flashDelta.luminanceDelta
                )
            )
            if let magDelta = strongMagneticDelta {
                notes.append(
                    String(
                        format: "磁場差 %.1f µT を観測しました（強磁性体の可能性を示唆）が、磁場差とRGB外観のみでは鉄・炭素鋼とステンレス（フェライト系等）を確定できないため判定不能とします。",
                        magDelta
                    )
                )
                return Decision(
                    predictedClass: .unknown,
                    candidates: [.carbonSteel, .stainless],
                    rationale: notes
                )
            } else {
                if mag.status == .measured, let delta = mag.deltaMicroTesla {
                    notes.append(
                        String(
                            format: "磁場差は %.1f µT と小さめですが、RGB画像とフラッシュ画像差だけでは銀色金属（ステンレス・アルミ・チタン・鉄系）を無理に識別せず判定不能とします。",
                            delta
                        )
                    )
                } else {
                    notes.append("RGB画像とフラッシュ画像差だけでは銀色金属（鉄・ステンレス・アルミ・チタン）を識別できないため判定不能とします。")
                }
                return Decision(
                    predictedClass: .unknown,
                    candidates: [.stainless, .aluminum, .titanium, .carbonSteel],
                    rationale: notes
                )
            }
        }

        // 5. Warm reddish-orange hue -> Copper candidate
        let isCopperHue = (hueDeg >= 5.0 && hueDeg <= 28.0) && (r > g) && (g > b) && ((r - g) >= 0.05) && ((g - b) >= 0.03)
        if isCopperHue && sat >= 0.20 && sat <= 0.85 {
            notes.append(
                String(
                    format: "赤橙系の金属色相（色相 %.1f°、彩度 %.2f、RGB=(%.2f, %.2f, %.2f)）は銅の外観特徴に一致します。",
                    hueDeg, sat, r, g, b
                )
            )
            if let magDelta = strongMagneticDelta {
                notes.append(
                    String(
                        format: "ただし強い磁場差（%.1f µT）を同時に観測したため、銅めっき鋼材等の可能性を考慮し判定不能（銅候補）とします。",
                        magDelta
                    )
                )
                return Decision(
                    predictedClass: .unknown,
                    candidates: [.copper, .carbonSteel],
                    rationale: notes
                )
            }
            if flash.clippedWhiteRatio >= 0.35 {
                notes.append("フラッシュ画像に白飛びが見られますが、通常光側の外観色から銅候補と推定しました。")
            }
            return Decision(
                predictedClass: .copper,
                candidates: [.copper],
                rationale: notes
            )
        }

        // 6. Borderline Copper / Brass hue
        if hueDeg > 28.0 && hueDeg < 34.0 && sat >= 0.20 && r > b && g > b {
            notes.append(
                String(
                    format: "色相 %.1f°（彩度 %.2f）は銅と真鍮の境界領域にあたるため判定不能とし、両方を候補とします。",
                    hueDeg, sat
                )
            )
            return Decision(
                predictedClass: .unknown,
                candidates: [.copper, .brass],
                rationale: notes
            )
        }

        // 7. Warm yellow-gold hue -> Brass candidate
        let isBrassHue = (hueDeg >= 34.0 && hueDeg <= 62.0) && (r >= g) && (g > b) && ((r - b) >= 0.12) && ((g - b) >= 0.08)
        if isBrassHue && sat >= 0.20 && sat <= 0.85 {
            notes.append(
                String(
                    format: "黄銅系の金属色相（色相 %.1f°、彩度 %.2f、RGB=(%.2f, %.2f, %.2f)）は真鍮の外観特徴に一致します。",
                    hueDeg, sat, r, g, b
                )
            )
            if let magDelta = strongMagneticDelta {
                notes.append(
                    String(
                        format: "ただし強い磁場差（%.1f µT）を同時に観測したため、真鍮めっき鋼材等の可能性を考慮し判定不能（真鍮候補）とします。",
                        magDelta
                    )
                )
                return Decision(
                    predictedClass: .unknown,
                    candidates: [.brass, .carbonSteel],
                    rationale: notes
                )
            }
            return Decision(
                predictedClass: .brass,
                candidates: [.brass],
                rationale: notes
            )
        }

        // 8. Any other chromatic hue (painted surface, anodized coating, plastic, wood, etc.)
        notes.append(
            String(
                format: "色相 %.1f°・彩度 %.2f は銅・真鍮の金属色範囲外であり、塗装・表面処理・非金属・未知材料の可能性があるため判定不能とします。",
                hueDeg, sat
            )
        )
        return Decision(
            predictedClass: .unknown,
            candidates: [.nonMetal],
            rationale: notes
        )
    }

    /// Calibrated / linear-RAW CIE L*a*b* rule evaluation preserving FR-05 & FR-06 safety guards.
    private func evaluateWithRadiometricLab(
        raw: RawRadiometricFeatureSet,
        mag: MagneticFieldReading
    ) -> Decision {
        var notes: [String] = []
        let calibTag = raw.usedColorCheckerCalibration ? "ColorChecker校正済み" : "線形RAW(未校正)"

        // 1. Severe RAW saturation guard
        if raw.ambientLinear.clippedRatio >= 0.35 && raw.flashLinear.clippedRatio >= 0.35 {
            notes.append(
                String(
                    format: "RAW画像で通常光(%.0f%%)・フラッシュ(%.0f%%)ともに飽和率が高く、色度計測が困難なため判定不能とします。",
                    raw.ambientLinear.clippedRatio * 100,
                    raw.flashLinear.clippedRatio * 100
                )
            )
            return Decision(predictedClass: .unknown, candidates: [], rationale: notes)
        }

        // 2. Choose best Lab representation: prefer isolated linear flash-only Lab when SNR, lightness, and exposure stability are sufficient
        let selectedLab: RobustLabStats
        let sourceLabel: String
        if let flashLab = raw.flashOnlyLab,
           raw.flashLinear.clippedRatio < 0.35,
           raw.linearFlashDelta.flashContributionRatio >= 0.15,
           raw.linearFlashDelta.qualityWarning == nil,
           flashLab.medianL >= 10.0 {
            selectedLab = flashLab
            sourceLabel = "\(calibTag)・線形フラッシュ差分Lab (η=\(String(format: "%.2f", raw.linearFlashDelta.flashContributionRatio)))"
        } else if let ambLab = raw.ambientLab {
            selectedLab = ambLab
            sourceLabel = "\(calibTag)・通常光線形Lab"
            if let warn = raw.linearFlashDelta.qualityWarning {
                notes.append(warn)
            }
        } else if let flashLab = raw.flashOnlyLab {
            selectedLab = flashLab
            sourceLabel = "\(calibTag)・線形フラッシュ差分Lab"
        } else {
            return Decision(predictedClass: .unknown, candidates: [], rationale: ["有効なLab特徴を取得できませんでした。"])
        }

        // 3. Severe darkness guard in Lab L*
        if selectedLab.medianL < 8.0 {
            notes.append("線形Lab明度 L*=\(String(format: "%.1f", selectedLab.medianL)) が極端に低いため判定不能とします。")
            return Decision(predictedClass: .unknown, candidates: [], rationale: notes)
        }

        let lStar = selectedLab.medianL
        let aStar = selectedLab.medianA
        let bStar = selectedLab.medianB
        let chroma = selectedLab.medianChroma
        let hueDeg = selectedLab.hueAngleDegrees

        let strongMagneticDelta: Double? = {
            guard mag.status == .measured, let delta = mag.deltaMicroTesla else { return nil }
            return delta >= 30.0 ? delta : nil
        }()

        // 4. Low chroma -> Silvery / achromatic metallic region (NEVER force-classify per FR-06)
        if chroma < 11.0 {
            notes.append(
                String(
                    format: "%@ にて低彩度無彩色（L*=%.1f, a*=%+.1f, b*=%+.1f, C*=%.1f）を観測しました。",
                    sourceLabel, lStar, aStar, bStar, chroma
                )
            )
            if let magDelta = strongMagneticDelta {
                notes.append(
                    String(
                        format: "磁場差 %.1f µT を観測しました（強磁性候補: 鉄・炭素鋼 / フェライト系ステンレス）が、色度と磁場差のみでは単独確定せず判定不能とします。",
                        magDelta
                    )
                )
                return Decision(predictedClass: .unknown, candidates: [.carbonSteel, .stainless], rationale: notes)
            } else {
                // Order silvery candidates using physical reflectance hints without forcing a decision
                let orderedCandidates: [MaterialClass]
                if raw.usedColorCheckerCalibration && lStar >= 82.0 {
                    orderedCandidates = [.aluminum, .stainless, .titanium, .carbonSteel]
                } else if raw.usedColorCheckerCalibration && lStar <= 66.0 {
                    orderedCandidates = [.titanium, .carbonSteel, .stainless, .aluminum]
                } else {
                    orderedCandidates = [.stainless, .aluminum, .titanium, .carbonSteel]
                }
                notes.append("銀色金属群（ステンレス・アルミ・チタン・鉄系）は表面粗さや酸化の影響が大きいため、Lab色度のみでは無理に単独確定せず判定不能とします。")
                return Decision(predictedClass: .unknown, candidates: orderedCandidates, rationale: notes)
            }
        }

        // 5. Copper region in CIE Lab (high +a*, positive +b*, reddish-orange Lab hue angle ~25°..63°)
        if chroma >= 14.0 && aStar >= 14.0 && bStar >= 8.0 && hueDeg >= 25.0 && hueDeg <= 63.0 {
            notes.append(
                String(
                    format: "%@ にて銅特有の赤橙色度（L*=%.1f, a*=%+.1f, b*=%+.1f, C*=%.1f, h=%.1f°）を観測しました。",
                    sourceLabel, lStar, aStar, bStar, chroma, hueDeg
                )
            )
            if let magDelta = strongMagneticDelta {
                notes.append(String(format: "強い磁場差（%.1f µT）を同時観測したため銅めっき鋼材等の可能性を考慮し判定不能とします。", magDelta))
                return Decision(predictedClass: .unknown, candidates: [.copper, .carbonSteel], rationale: notes)
            }
            return Decision(predictedClass: .copper, candidates: [.copper], rationale: notes)
        }

        // 6. Copper / Brass boundary in Lab hue angle (63°..71°)
        if chroma >= 14.0 && hueDeg > 63.0 && hueDeg < 71.0 && bStar > 12.0 {
            notes.append(
                String(
                    format: "%@ の色相角 h=%.1f°（C*=%.1f）は銅と真鍮の境界領域のため判定不能とし両者を候補とします。",
                    sourceLabel, hueDeg, chroma
                )
            )
            return Decision(predictedClass: .unknown, candidates: [.copper, .brass], rationale: notes)
        }

        // 7. Brass region in CIE Lab (strong +b*, mild a*, golden-yellow Lab hue angle ~71°..102°)
        if chroma >= 15.0 && bStar >= 18.0 && aStar >= -8.0 && aStar <= 18.0 && hueDeg >= 71.0 && hueDeg <= 102.0 {
            notes.append(
                String(
                    format: "%@ にて真鍮特有の黄銅色度（L*=%.1f, a*=%+.1f, b*=%+.1f, C*=%.1f, h=%.1f°）を観測しました。",
                    sourceLabel, lStar, aStar, bStar, chroma, hueDeg
                )
            )
            if let magDelta = strongMagneticDelta {
                notes.append(String(format: "強い磁場差（%.1f µT）を同時観測したため真鍮めっき鋼材等の可能性を考慮し判定不能とします。", magDelta))
                return Decision(predictedClass: .unknown, candidates: [.brass, .carbonSteel], rationale: notes)
            }
            return Decision(predictedClass: .brass, candidates: [.brass], rationale: notes)
        }

        // 8. Other chromatic surfaces -> painted / anodized / non-metal
        notes.append(
            String(
                format: "%@ の色度（a*=%+.1f, b*=%+.1f, C*=%.1f, h=%.1f°）は銅・真鍮の金属色範囲外であり、塗装・アルマイト・非金属の可能性があるため判定不能とします。",
                sourceLabel, aStar, bStar, chroma, hueDeg
            )
        )
        return Decision(predictedClass: .unknown, candidates: [.nonMetal], rationale: notes)
    }

    private func rgbToHueSaturation(r: Double, g: Double, b: Double) -> (hueDeg: Double, saturation: Double) {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC

        let saturation = maxC > 0 ? delta / maxC : 0.0
        guard delta > 1e-6 else {
            return (0.0, 0.0)
        }

        var hue: Double
        if maxC == r {
            hue = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
        } else if maxC == g {
            hue = 60.0 * (((b - r) / delta) + 2.0)
        } else {
            hue = 60.0 * (((r - g) / delta) + 4.0)
        }
        if hue < 0 {
            hue += 360.0
        }
        return (hue, saturation)
    }
}
