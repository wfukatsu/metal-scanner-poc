import CoreGraphics
import Foundation
import MetalScannerCore
import Vision

/// Reads material label text on-device via Vision OCR and parses grade, thickness,
/// and lot/material number as unconfirmed candidates (QTY-15).
public struct MaterialLabelOCRService: Sendable {
    private let parser = MaterialLabelOCRParser()

    public init() {}

    public func recognizeLabel(in cgImage: CGImage) async throws -> MaterialLabelOCRCandidate {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US", "ja-JP"]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])

            let lines: [String] = (request.results ?? []).compactMap { obs in
                obs.topCandidates(1).first?.string
            }
            let combined = lines.joined(separator: "\n")
            return self.parser.parse(text: combined)
        }.value
    }
}
