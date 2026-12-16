import Foundation

// MARK: - Phase 3: Multi-Angle BRDF & Anisotropy Feature Extraction (Issue #3)

/// Standard off-normal tilt protocol avoiding 0° retroreflective flash clipping.
public enum StandardCaptureAngle: Double, Codable, CaseIterable, Sendable, Identifiable {
    case deg15 = 15.0
    case deg30 = 30.0
    case deg45 = 45.0

    public var id: Double { rawValue }

    public var displayNameJa: String {
        switch self {
        case .deg15: return "15°（近鏡面・高SNR）"
        case .deg30: return "30°（標準色度計測）"
        case .deg45: return "45°（広角散乱・粗さ計測）"
        }
    }
}

/// Single-angle optical observation within a multi-angle capture session.
public struct AngleObservation: Codable, Equatable, Sendable, Identifiable {
    public let observationId: String
    public let targetAngleDeg: Double
    public let measuredTiltDeg: Double
    public let azimuthDeg: Double
    public let distanceMeters: Double?
    public let linearFlashDelta: LinearFlashDelta
    public let ambientLab: RobustLabStats
    public let flashOnlyLab: RobustLabStats?
    public let structureTensorAnisotropy: Double
    public let ambientDNGFilename: String?
    public let flashDNGFilename: String?

    public var id: String { observationId }

    public init(
        observationId: String = UUID().uuidString.lowercased(),
        targetAngleDeg: Double,
        measuredTiltDeg: Double,
        azimuthDeg: Double = 0.0,
        distanceMeters: Double? = nil,
        linearFlashDelta: LinearFlashDelta,
        ambientLab: RobustLabStats,
        flashOnlyLab: RobustLabStats? = nil,
        structureTensorAnisotropy: Double = 0.0,
        ambientDNGFilename: String? = nil,
        flashDNGFilename: String? = nil
    ) {
        self.observationId = observationId
        self.targetAngleDeg = targetAngleDeg
        self.measuredTiltDeg = measuredTiltDeg
        self.azimuthDeg = azimuthDeg
        self.distanceMeters = distanceMeters
        self.linearFlashDelta = linearFlashDelta
        self.ambientLab = ambientLab
        self.flashOnlyLab = flashOnlyLab
        self.structureTensorAnisotropy = min(1.0, max(0.0, structureTensorAnisotropy))
        self.ambientDNGFilename = ambientDNGFilename
        self.flashDNGFilename = flashDNGFilename
    }

    enum CodingKeys: String, CodingKey {
        case observationId = "observation_id"
        case targetAngleDeg = "target_angle_deg"
        case measuredTiltDeg = "measured_tilt_deg"
        case azimuthDeg = "azimuth_deg"
        case distanceMeters = "distance_meters"
        case linearFlashDelta = "linear_flash_delta"
        case ambientLab = "ambient_lab"
        case flashOnlyLab = "flash_only_lab"
        case structureTensorAnisotropy = "structure_tensor_anisotropy"
        case ambientDNGFilename = "ambient_dng_filename"
        case flashDNGFilename = "flash_dng_filename"
    }
}

/// Aggregated BRDF / reflectance-decay / dichromatic-shift descriptors across multiple angles.
public struct MultiAngleBRDFSummary: Codable, Equatable, Sendable {
    /// Positive slope `-d(log(deltaY + eps)) / d(theta_deg)`.
    /// Higher values indicate sharper specular falloff (smoother mirror/BA finish);
    /// values near zero indicate broad Lambertian/rough/blasted scattering.
    public let specularDecaySlope: Double
    /// Euclidean shift in `(a*, b*)` between smallest and largest tilt angles.
    /// Large shifts with high flash luminance drop suggest dielectric dichromatic reflection.
    public let chromaShiftAcrossAngles: Double
    /// Mean 2D structure-tensor anisotropy index in `[0, 1]` (detects hairline / rolling marks).
    public let meanAnisotropyIndex: Double
    /// Ratio of flash luminance between 0° and 90° azimuth observations at matching tilt (nil if not captured).
    public let azimuthalReflectanceRatio: Double?
    /// Tilt angle with the lowest clipping and best flash SNR for representative colorimetry.
    public let recommendedPrimaryAngleDeg: Double
    public let angleCount: Int
    public let observations: [AngleObservation]

    public init(
        specularDecaySlope: Double,
        chromaShiftAcrossAngles: Double,
        meanAnisotropyIndex: Double,
        azimuthalReflectanceRatio: Double?,
        recommendedPrimaryAngleDeg: Double,
        angleCount: Int,
        observations: [AngleObservation]
    ) {
        self.specularDecaySlope = specularDecaySlope
        self.chromaShiftAcrossAngles = chromaShiftAcrossAngles
        self.meanAnisotropyIndex = meanAnisotropyIndex
        self.azimuthalReflectanceRatio = azimuthalReflectanceRatio
        self.recommendedPrimaryAngleDeg = recommendedPrimaryAngleDeg
        self.angleCount = angleCount
        self.observations = observations
    }

    enum CodingKeys: String, CodingKey {
        case specularDecaySlope = "specular_decay_slope"
        case chromaShiftAcrossAngles = "chroma_shift_across_angles"
        case meanAnisotropyIndex = "mean_anisotropy_index"
        case azimuthalReflectanceRatio = "azimuthal_reflectance_ratio"
        case recommendedPrimaryAngleDeg = "recommended_primary_angle_deg"
        case angleCount = "angle_count"
        case observations
    }
}

public struct MultiAngleBRDFAnalyzer: Sendable {
    public init() {}

    /// Checks whether the device tilt from vertical/normal is within tolerance of a target capture angle.
    public func isWithinAngleTolerance(
        measuredTiltDeg: Double,
        targetAngleDeg: Double,
        toleranceDeg: Double = 3.0
    ) -> Bool {
        abs(measuredTiltDeg - targetAngleDeg) <= toleranceDeg
    }

    /// Computes tilt angle in degrees `[0, 90]` from a normalized gravity vector `(gx, gy, gz)`
    /// assuming the specimen lies on a horizontal workbench (flat screen facing up => 0° normal incidence).
    public func tiltAngleFromHorizontalPlane(gx: Double, gy: Double, gz: Double) -> Double {
        let norm = sqrt(gx * gx + gy * gy + gz * gz)
        guard norm > 1e-6 else { return 0.0 }
        let cosTheta = min(1.0, max(0.0, abs(gz) / norm))
        return acos(cosTheta) * 180.0 / .pi
    }

    /// Computes directional texture anisotropy in `[0, 1]` using the 2D gradient structure tensor
    /// `(lambda1 - lambda2) / (lambda1 + lambda2 + eps)` over linear luminance.
    /// Hairline / brushed / rolled surfaces exhibit high anisotropy (> 0.45); isotropic matte/blasted surfaces are near 0.
    public func computeStructureTensorAnisotropy(from buffer: LinearRGBImageBuffer) -> Double {
        let w = buffer.width
        let h = buffer.height
        guard w >= 3, h >= 3 else { return 0.0 }

        var luma = [Double](repeating: 0.0, count: w * h)
        for i in 0..<(w * h) {
            luma[i] = buffer.pixels[i].linearLuminance
        }

        var jxx = 0.0
        var jyy = 0.0
        var jxy = 0.0
        var count = 0

        for y in 1..<(h - 1) {
            let rowPrev = (y - 1) * w
            let rowCurr = y * w
            let rowNext = (y + 1) * w
            for x in 1..<(w - 1) {
                // Skip saturated neighborhoods
                if buffer.pixels[rowCurr + x].isSaturated { continue }

                // 3x3 Sobel kernels
                let gx = -luma[rowPrev + x - 1] + luma[rowPrev + x + 1]
                    - 2.0 * luma[rowCurr + x - 1] + 2.0 * luma[rowCurr + x + 1]
                    - luma[rowNext + x - 1] + luma[rowNext + x + 1]
                let gy = -luma[rowPrev + x - 1] - 2.0 * luma[rowPrev + x] - luma[rowPrev + x + 1]
                    + luma[rowNext + x - 1] + 2.0 * luma[rowNext + x] + luma[rowNext + x + 1]

                jxx += gx * gx
                jyy += gy * gy
                jxy += gx * gy
                count += 1
            }
        }

        guard count > 0 else { return 0.0 }
        let trace = jxx + jyy
        guard trace > 1e-12 else { return 0.0 }
        let diff = jxx - jyy
        let disc = sqrt(diff * diff + 4.0 * jxy * jxy)
        let anisotropy = disc / trace
        return round4(min(1.0, max(0.0, anisotropy)))
    }

    /// Aggregates multi-angle observations into BRDF roughness decay, dichromatic chroma shift, and anisotropy features.
    public func summarize(observations: [AngleObservation]) -> MultiAngleBRDFSummary {
        guard !observations.isEmpty else {
            return MultiAngleBRDFSummary(
                specularDecaySlope: 0.0,
                chromaShiftAcrossAngles: 0.0,
                meanAnisotropyIndex: 0.0,
                azimuthalReflectanceRatio: nil,
                recommendedPrimaryAngleDeg: 30.0,
                angleCount: 0,
                observations: []
            )
        }

        // Group primary azimuth (|azimuth| < 45°) sorted by measured tilt angle for decay slope
        let primaryAzimuth = observations
            .filter { abs($0.azimuthDeg) < 45.0 }
            .sorted { $0.measuredTiltDeg < $1.measuredTiltDeg }
        let tiltSeries = primaryAzimuth.count >= 2
            ? primaryAzimuth
            : observations.sorted { $0.measuredTiltDeg < $1.measuredTiltDeg }

        // 1. Specular decay slope: linear OLS of -log(max(deltaY, 0) + eps) vs tiltAngleDeg
        let decaySlope: Double
        if tiltSeries.count >= 2 {
            let eps = 1e-4
            let xs = tiltSeries.map { $0.measuredTiltDeg }
            let ys = tiltSeries.map { log(max(0.0, $0.linearFlashDelta.deltaLuminance) + eps) }
            let meanX = xs.reduce(0, +) / Double(xs.count)
            let meanY = ys.reduce(0, +) / Double(ys.count)
            var num = 0.0
            var den = 0.0
            for i in 0..<xs.count {
                let dx = xs[i] - meanX
                num += dx * (ys[i] - meanY)
                den += dx * dx
            }
            // Positive decay slope = intensity decreases as tilt angle increases
            decaySlope = den > 1e-6 ? -(num / den) : 0.0
        } else {
            decaySlope = 0.0
        }

        // 2. Chroma shift across angles (smallest tilt vs largest tilt)
        let chromaShift: Double
        if let first = tiltSeries.first, let last = tiltSeries.last, tiltSeries.count >= 2 {
            let lab1 = first.flashOnlyLab ?? first.ambientLab
            let lab2 = last.flashOnlyLab ?? last.ambientLab
            let da = lab1.medianA - lab2.medianA
            let db = lab1.medianB - lab2.medianB
            chromaShift = sqrt(da * da + db * db)
        } else {
            chromaShift = 0.0
        }

        // 3. Mean anisotropy
        let meanAniso = observations.map(\.structureTensorAnisotropy).reduce(0, +) / Double(observations.count)

        // 4. Optional azimuthal ratio (0° vs 90° at closest matching tilt)
        let az0 = observations.filter { abs($0.azimuthDeg) < 30.0 }
        let az90 = observations.filter { abs(abs($0.azimuthDeg) - 90.0) < 30.0 }
        var azRatio: Double? = nil
        if let a0 = az0.min(by: { abs($0.targetAngleDeg - 30.0) < abs($1.targetAngleDeg - 30.0) }),
           let a90 = az90.min(by: { abs($0.targetAngleDeg - a0.targetAngleDeg) < abs($1.targetAngleDeg - a0.targetAngleDeg) }) {
            let y0 = max(1e-5, a0.linearFlashDelta.deltaLuminance)
            let y90 = max(1e-5, a90.linearFlashDelta.deltaLuminance)
            azRatio = round4(max(y0, y90) / min(y0, y90))
        }

        // 5. Recommended primary angle: prefer lowest clipping and strong flash contribution near 30°
        let bestObs = observations.max { lhs, rhs in
            angleQualityScore(lhs) < angleQualityScore(rhs)
        } ?? observations[0]

        return MultiAngleBRDFSummary(
            specularDecaySlope: round4(decaySlope),
            chromaShiftAcrossAngles: round4(chromaShift),
            meanAnisotropyIndex: round4(meanAniso),
            azimuthalReflectanceRatio: azRatio,
            recommendedPrimaryAngleDeg: bestObs.targetAngleDeg,
            angleCount: observations.count,
            observations: observations
        )
    }

    private func angleQualityScore(_ obs: AngleObservation) -> Double {
        let clipPenalty = obs.ambientLab.clippedRatio * 3.0
        let snrBonus = min(2.0, max(0.0, obs.linearFlashDelta.flashContributionRatio))
        let midAngleBonus = 1.0 - min(1.0, abs(obs.measuredTiltDeg - 30.0) / 45.0)
        return snrBonus + midAngleBonus - clipPenalty
    }

    private func round4(_ v: Double) -> Double {
        guard v.isFinite else { return 0.0 }
        return (v * 10_000.0).rounded() / 10_000.0
    }
}
