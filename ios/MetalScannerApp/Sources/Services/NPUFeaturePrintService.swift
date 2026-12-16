import CoreGraphics
import CoreML
import Foundation
import MetalScannerCore
import Vision

public enum NPUFeaturePrintError: LocalizedError, Sendable {
    case emptyObservation
    case unsupportedElementType(Int)
    case unexpectedByteLength(expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .emptyObservation:
            return "Vision FeaturePrint の抽出結果が空でした。"
        case .unsupportedElementType(let raw):
            return "未対応の FeaturePrint 要素型です（rawValue: \(raw)）。"
        case .unexpectedByteLength(let expected, let actual):
            return "FeaturePrint データ長が一致しません（期待: \(expected)B, 実際: \(actual)B）。"
        }
    }
}

/// Extracts 768-dim visual embeddings from ambient + flash ROI images using Vision's
/// `VNGenerateImageFeaturePrintRequest` (Revision 2), preferring the iPhone's Apple Neural Engine (NPU).
/// Intentionally non-`@MainActor` so background Vision execution never triggers main-actor isolation traps.
public struct NPUFeaturePrintService: Sendable {
    private let vectorBuilder = MultimodalFeatureVectorBuilder()

    public init() {}

    /// Returns true if an Apple Neural Engine (NPU) compute device is exposed by Core ML on this hardware.
    public static var isNeuralEnginePresent: Bool {
        MLComputeDevice.allComputeDevices.contains { device in
            if case .neuralEngine = device {
                return true
            }
            return false
        }
    }

    public static var backendSummary: String {
        if isNeuralEnginePresent {
            return "Apple Neural Engine (NPU) + Core ML (.all)"
        }
        return "Core ML (.all / CPU・GPU フォールバック)"
    }

    public func extractEmbedding(from cgImage: CGImage) throws -> [Float] {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        request.imageCropAndScaleOption = .scaleFill

        // Prefer Apple Neural Engine (NPU) explicitly when present on this device.
        if let aneDevice = Self.preferredNeuralEngineDevice() {
            request.setComputeDevice(aneDevice, for: .main)
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        guard let observation = request.results?.first else {
            throw NPUFeaturePrintError.emptyObservation
        }

        let count = observation.elementCount
        let data = observation.data

        switch observation.elementType {
        case .float:
            let expectedBytes = count * MemoryLayout<Float>.stride
            guard data.count >= expectedBytes else {
                throw NPUFeaturePrintError.unexpectedByteLength(expected: expectedBytes, actual: data.count)
            }
            return data.withUnsafeBytes { raw in
                let typed = raw.bindMemory(to: Float.self)
                return Array(typed.prefix(count))
            }
        case .double:
            let expectedBytes = count * MemoryLayout<Double>.stride
            guard data.count >= expectedBytes else {
                throw NPUFeaturePrintError.unexpectedByteLength(expected: expectedBytes, actual: data.count)
            }
            return data.withUnsafeBytes { raw in
                let typed = raw.bindMemory(to: Double.self)
                return typed.prefix(count).map { Float($0) }
            }
        default:
            throw NPUFeaturePrintError.unsupportedElementType(Int(observation.elementType.rawValue))
        }
    }

    /// Builds the 1,568-dim v2 multimodal feature vector (768 ambient + 768 flash + 32 optical/RAW/Lab/BRDF/magnetic).
    public func extractMultimodalVector(
        ambientROI: CGImage,
        flashROI: CGImage,
        features: FeatureSet
    ) throws -> [Float] {
        let ambientEmb = try extractEmbedding(from: ambientROI)
        let flashEmb = try extractEmbedding(from: flashROI)
        return try vectorBuilder.buildV2(
            ambientVisionEmbedding: ambientEmb,
            flashVisionEmbedding: flashEmb,
            features: features
        )
    }

    private static func preferredNeuralEngineDevice() -> MLComputeDevice? {
        for device in MLComputeDevice.allComputeDevices {
            if case .neuralEngine = device {
                return device
            }
        }
        return nil
    }
}
