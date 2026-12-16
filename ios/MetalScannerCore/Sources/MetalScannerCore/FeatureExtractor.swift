import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public enum FeatureExtractionError: Error, Equatable, Sendable {
    case emptyImage
    case invalidBufferSize(expected: Int, actual: Int)
    case cgImageRenderFailed
}

/// Deterministic 8-bit RGBA image buffer in sRGB space.
public struct RGBAImageBuffer: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let bytes: [UInt8]

    public init(width: Int, height: Int, bytes: [UInt8]) throws {
        guard width > 0, height > 0 else {
            throw FeatureExtractionError.emptyImage
        }
        let expected = width * height * 4
        guard bytes.count == expected else {
            throw FeatureExtractionError.invalidBufferSize(expected: expected, actual: bytes.count)
        }
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    /// Convenience factory for uniform synthetic test buffers.
    public static func solid(
        width: Int = 16,
        height: Int = 16,
        r: UInt8,
        g: UInt8,
        b: UInt8,
        a: UInt8 = 255
    ) throws -> RGBAImageBuffer {
        guard width > 0, height > 0 else {
            throw FeatureExtractionError.emptyImage
        }
        var data = [UInt8]()
        data.reserveCapacity(width * height * 4)
        for _ in 0..<(width * height) {
            data.append(r)
            data.append(g)
            data.append(b)
            data.append(a)
        }
        return try RGBAImageBuffer(width: width, height: height, bytes: data)
    }
}

public struct FeatureExtractor: Sendable {
    /// Pixel threshold (0...255) above which a pixel is considered clipped white.
    public let clippedWhiteThreshold: UInt8

    public init(clippedWhiteThreshold: UInt8 = 250) {
        self.clippedWhiteThreshold = clippedWhiteThreshold
    }

    public func computeStats(from buffer: RGBAImageBuffer) throws -> ImageROIStats {
        let pixelCount = buffer.width * buffer.height
        guard pixelCount > 0 else {
            throw FeatureExtractionError.emptyImage
        }

        var sumR: Double = 0
        var sumG: Double = 0
        var sumB: Double = 0
        var sumSat: Double = 0
        var sumLum: Double = 0
        var clippedCount: Int = 0

        let inv255 = 1.0 / 255.0
        var idx = 0
        let count = buffer.bytes.count
        while idx < count {
            let rByte = buffer.bytes[idx]
            let gByte = buffer.bytes[idx + 1]
            let bByte = buffer.bytes[idx + 2]

            let r = Double(rByte) * inv255
            let g = Double(gByte) * inv255
            let b = Double(bByte) * inv255

            sumR += r
            sumG += g
            sumB += b

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0.0
            sumSat += sat

            // Rec. 709 sRGB relative luma
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            sumLum += lum

            if rByte >= clippedWhiteThreshold && gByte >= clippedWhiteThreshold && bByte >= clippedWhiteThreshold {
                clippedCount += 1
            }

            idx += 4
        }

        let n = Double(pixelCount)
        return ImageROIStats(
            rgb: ChannelRGBStats(
                meanR: round6(sumR / n),
                meanG: round6(sumG / n),
                meanB: round6(sumB / n)
            ),
            meanSaturation: round6(sumSat / n),
            meanLuminance: round6(sumLum / n),
            clippedWhiteRatio: round6(Double(clippedCount) / n),
            pixelCount: pixelCount
        )
    }

    public func extractFeatures(
        ambient: RGBAImageBuffer,
        flash: RGBAImageBuffer,
        magneticField: MagneticFieldReading,
        rawRadiometric: RawRadiometricFeatureSet? = nil,
        multiAngleBRDF: MultiAngleBRDFSummary? = nil
    ) throws -> FeatureSet {
        let ambientStats = try computeStats(from: ambient)
        let flashStats = try computeStats(from: flash)
        let delta = FlashImageDelta(
            luminanceDelta: round6(flashStats.meanLuminance - ambientStats.meanLuminance),
            saturationDelta: round6(flashStats.meanSaturation - ambientStats.meanSaturation),
            rDelta: round6(flashStats.rgb.meanR - ambientStats.rgb.meanR),
            gDelta: round6(flashStats.rgb.meanG - ambientStats.rgb.meanG),
            bDelta: round6(flashStats.rgb.meanB - ambientStats.rgb.meanB),
            measurementNote: MetalScannerConstants.flashDeltaMeasurementNote
        )
        return FeatureSet(
            ambient: ambientStats,
            flash: flashStats,
            flashDelta: delta,
            magneticField: magneticField,
            rawRadiometric: rawRadiometric,
            multiAngleBRDF: multiAngleBRDF
        )
    }

    /// Computes linear RAW radiometric stats, exposure-normalized flash subtraction,
    /// and robust CIE L*a*b* stats (optionally calibrated via ColorChecker RPCC/CCM).
    public func extractRawRadiometricFeatures(
        ambientLinear: LinearRGBImageBuffer,
        flashLinear: LinearRGBImageBuffer,
        ambientMeta: RawExposureMetadata? = nil,
        flashMeta: RawExposureMetadata? = nil,
        calibration: ColorCalibrationProfile? = nil,
        distanceMeters: Double? = nil
    ) throws -> RawRadiometricFeatureSet {
        let processor = RawRadiometricProcessor()
        let colorimetry = ColorimetryEngine()

        let ambStats = try processor.computeLinearStats(from: ambientLinear)
        let flStats = try processor.computeLinearStats(from: flashLinear)
        let delta = processor.computeLinearFlashDelta(
            ambientStats: ambStats,
            flashStats: flStats,
            ambientMeta: ambientMeta,
            flashMeta: flashMeta,
            distanceMeters: distanceMeters
        )

        // For 1-point Torch white-reference calibration, apply only to isolated flash-only Lab
        // (ambient frame stays in fixed-WB D65 space); 24-patch ColorChecker profiles apply to both.
        let ambientCalibration: ColorCalibrationProfile? =
            (calibration?.modelType == .whiteReference1Point) ? nil : calibration
        let ambientLab = colorimetry.computeRobustLabStats(
            from: ambientLinear,
            calibration: ambientCalibration
        )

        // Compute flash-only Lab when positive linear flash response exists
        let flashOnlyLab: RobustLabStats?
        if delta.deltaLuminance > 1e-4 {
            let lab = colorimetry.computeLabFromLinearTriplet(
                r: max(0.0, delta.deltaR),
                g: max(0.0, delta.deltaG),
                b: max(0.0, delta.deltaB),
                calibration: calibration
            )
            flashOnlyLab = RobustLabStats(
                medianL: (lab.l * 10_000.0).rounded() / 10_000.0,
                medianA: (lab.a * 10_000.0).rounded() / 10_000.0,
                medianB: (lab.b * 10_000.0).rounded() / 10_000.0,
                medianChroma: (lab.chroma * 10_000.0).rounded() / 10_000.0,
                hueAngleDegrees: (lab.hueAngleDegrees * 10_000.0).rounded() / 10_000.0,
                trimmedMeanL: (lab.l * 10_000.0).rounded() / 10_000.0,
                trimmedMeanA: (lab.a * 10_000.0).rounded() / 10_000.0,
                trimmedMeanB: (lab.b * 10_000.0).rounded() / 10_000.0,
                p10L: (lab.l * 10_000.0).rounded() / 10_000.0,
                p90L: (lab.l * 10_000.0).rounded() / 10_000.0,
                iqrL: 0.0,
                iqrA: 0.0,
                iqrB: 0.0,
                clippedRatio: flStats.clippedRatio,
                validPixelCount: min(ambStats.validPixelCount, flStats.validPixelCount)
            )
        } else {
            flashOnlyLab = nil
        }

        return RawRadiometricFeatureSet(
            ambientLinear: ambStats,
            flashLinear: flStats,
            linearFlashDelta: delta,
            ambientLab: ambientLab,
            flashOnlyLab: flashOnlyLab,
            calibrationProfileId: calibration?.profileId,
            usedColorCheckerCalibration: calibration != nil
        )
    }

    #if canImport(CoreGraphics)
    public func cropROI(from image: CGImage, roi: ROIRectNormalized) -> CGImage? {
        let width = Double(image.width)
        let height = Double(image.height)
        guard width > 0, height > 0 else { return nil }

        let cropX = max(0.0, min(width - 1.0, floor(roi.x * width)))
        let cropY = max(0.0, min(height - 1.0, floor(roi.y * height)))
        let cropW = max(1.0, min(width - cropX, floor(roi.width * width)))
        let cropH = max(1.0, min(height - cropY, floor(roi.height * height)))

        let rect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
        return image.cropping(to: rect)
    }

    public func makeRGBABuffer(from image: CGImage, maxDimension: Int = 512) throws -> RGBAImageBuffer {
        let srcW = image.width
        let srcH = image.height
        guard srcW > 0, srcH > 0 else {
            throw FeatureExtractionError.emptyImage
        }

        let scale = min(1.0, Double(maxDimension) / Double(max(srcW, srcH)))
        let dstW = max(1, Int((Double(srcW) * scale).rounded()))
        let dstH = max(1, Int((Double(srcH) * scale).rounded()))

        var bytes = [UInt8](repeating: 0, count: dstW * dstH * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        let rendered: Bool = bytes.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: dstW,
                      height: dstH,
                      bitsPerComponent: 8,
                      bytesPerRow: dstW * 4,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
            return true
        }

        guard rendered else {
            throw FeatureExtractionError.cgImageRenderFailed
        }
        return try RGBAImageBuffer(width: dstW, height: dstH, bytes: bytes)
    }

    public func extractFeatures(
        ambientROI: CGImage,
        flashROI: CGImage,
        magneticField: MagneticFieldReading,
        maxDimension: Int = 512,
        rawRadiometric: RawRadiometricFeatureSet? = nil,
        multiAngleBRDF: MultiAngleBRDFSummary? = nil
    ) throws -> FeatureSet {
        let ambientBuf = try makeRGBABuffer(from: ambientROI, maxDimension: maxDimension)
        let flashBuf = try makeRGBABuffer(from: flashROI, maxDimension: maxDimension)
        return try extractFeatures(
            ambient: ambientBuf,
            flash: flashBuf,
            magneticField: magneticField,
            rawRadiometric: rawRadiometric,
            multiAngleBRDF: multiAngleBRDF
        )
    }
    #endif

    private func round6(_ value: Double) -> Double {
        (value * 1_000_000.0).rounded() / 1_000_000.0
    }
}
