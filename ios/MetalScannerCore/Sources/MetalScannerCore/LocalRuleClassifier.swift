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
