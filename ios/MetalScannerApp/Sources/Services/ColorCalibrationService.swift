import Foundation
import MetalScannerCore

/// Manages on-device ColorChecker 24-patch calibration profiles (Finlayson degree-2 RPCC / 3x3 CCM)
/// persisted in Application Support so scans automatically benefit from calibrated CIE L*a*b* colorimetry.
@MainActor
public final class ColorCalibrationService: ObservableObject {
    @Published public private(set) var activeProfile: ColorCalibrationProfile? = nil
    @Published public private(set) var lastCalibrationError: String? = nil

    private let calibrator = ColorCheckerCalibrator()
    private let storageURL: URL

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageURL = appSupport
                .appendingPathComponent("MetalScanner", isDirectory: true)
                .appendingPathComponent("color_calibration_profile.json")
        }
        loadPersistedProfile()
    }

    /// Samples the 24 ColorChecker patches (4 rows x 6 cols) from the inner 40% of each cell
    /// within a rectified linear RGB frame containing the chart, then fits an RPCC/CCM profile.
    @discardableResult
    public func calibrateFromRectifiedChart(
        linearChartImage: LinearRGBImageBuffer,
        modelType: ColorCorrectionModelType = .rootPolynomialDegree2,
        ridgeLambda: Double = 1e-4,
        illuminationMode: IlluminationMode = .torchPulse,
        lightingEnvId: String? = nil
    ) throws -> ColorCalibrationProfile {
        let patches = sample24PatchMedians(from: linearChartImage)
        return try calibrateFromPatchTriplets(
            patches,
            modelType: modelType,
            ridgeLambda: ridgeLambda,
            illuminationMode: illuminationMode,
            lightingEnvId: lightingEnvId
        )
    }

    @discardableResult
    public func calibrateFromPatchTriplets(
        _ patches: [(r: Double, g: Double, b: Double)],
        modelType: ColorCorrectionModelType = .rootPolynomialDegree2,
        ridgeLambda: Double = 1e-4,
        illuminationMode: IlluminationMode = .torchPulse,
        lightingEnvId: String? = nil
    ) throws -> ColorCalibrationProfile {
        do {
            let profile = try calibrator.calibrate(
                measuredPatches: patches,
                modelType: modelType,
                ridgeLambda: ridgeLambda,
                illuminationMode: illuminationMode,
                lightingEnvId: lightingEnvId
            )
            self.activeProfile = profile
            self.lastCalibrationError = nil
            persistProfile(profile)
            return profile
        } catch {
            self.lastCalibrationError = error.localizedDescription
            throw error
        }
    }

    /// Fits and persists a single-point white/gray card calibration profile from an isolated Torch/Flash linear delta,
    /// neutralizing the Torch LED chromaticity bias under fixed-WB linear DNG decoding.
    @discardableResult
    public func calibrateFromWhiteReferenceDelta(
        ambientLinear: LinearRGBImageBuffer,
        flashLinear: LinearRGBImageBuffer,
        ambientMeta: RawExposureMetadata? = nil,
        flashMeta: RawExposureMetadata? = nil,
        illuminationMode: IlluminationMode = .torchPulse,
        lightingEnvId: String? = nil
    ) throws -> ColorCalibrationProfile {
        do {
            let processor = RawRadiometricProcessor()
            let ambStats = try processor.computeLinearStats(from: ambientLinear)
            let flStats = try processor.computeLinearStats(from: flashLinear)
            let delta = processor.computeLinearFlashDelta(
                ambientStats: ambStats,
                flashStats: flStats,
                ambientMeta: ambientMeta,
                flashMeta: flashMeta
            )
            let profile = try calibrator.calibrateFromWhiteReference(
                deltaR: delta.deltaR,
                deltaG: delta.deltaG,
                deltaB: delta.deltaB,
                illuminationMode: illuminationMode,
                lightingEnvId: lightingEnvId
            )
            self.activeProfile = profile
            self.lastCalibrationError = nil
            persistProfile(profile)
            return profile
        } catch {
            self.lastCalibrationError = error.localizedDescription
            throw error
        }
    }

    public func clearProfile() {
        activeProfile = nil
        lastCalibrationError = nil
        try? FileManager.default.removeItem(at: storageURL)
    }

    /// Extracts robust median linear RGB triplets from each of the 4x6 patches (inner 40% area per cell).
    public func sample24PatchMedians(from buffer: LinearRGBImageBuffer) -> [(r: Double, g: Double, b: Double)] {
        let rows = 4
        let cols = 6
        let cellW = Double(buffer.width) / Double(cols)
        let cellH = Double(buffer.height) / Double(rows)
        var result: [(r: Double, g: Double, b: Double)] = []
        result.reserveCapacity(24)

        for row in 0..<rows {
            for col in 0..<cols {
                let xStart = max(0, Int(floor((Double(col) + 0.30) * cellW)))
                let xEnd = min(buffer.width, max(xStart + 1, Int(ceil((Double(col) + 0.70) * cellW))))
                let yStart = max(0, Int(floor((Double(row) + 0.30) * cellH)))
                let yEnd = min(buffer.height, max(yStart + 1, Int(ceil((Double(row) + 0.70) * cellH))))

                var rs: [Double] = []
                var gs: [Double] = []
                var bs: [Double] = []
                for y in yStart..<yEnd {
                    let rowOffset = y * buffer.width
                    for x in xStart..<xEnd {
                        let px = buffer.pixels[rowOffset + x]
                        if !px.isSaturated {
                            rs.append(px.r)
                            gs.append(px.g)
                            bs.append(px.b)
                        }
                    }
                }
                if rs.isEmpty {
                    let cx = min(buffer.width - 1, (xStart + xEnd) / 2)
                    let cy = min(buffer.height - 1, (yStart + yEnd) / 2)
                    let px = buffer.pixels[cy * buffer.width + cx]
                    result.append((px.r, px.g, px.b))
                } else {
                    rs.sort()
                    gs.sort()
                    bs.sort()
                    let mid = rs.count / 2
                    result.append((rs[mid], gs[mid], bs[mid]))
                }
            }
        }
        return result
    }

    private func loadPersistedProfile() {
        guard let data = try? Data(contentsOf: storageURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(ColorCalibrationProfile.self, from: data) {
            self.activeProfile = decoded
        }
    }

    private func persistProfile(_ profile: ColorCalibrationProfile) {
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(profile) {
            try? data.write(to: storageURL, options: [.atomic])
        }
    }
}
