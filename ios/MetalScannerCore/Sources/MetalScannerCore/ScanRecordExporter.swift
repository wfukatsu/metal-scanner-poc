import Foundation

public enum ScanExportError: Error, Equatable, Sendable {
    case encodingFailed
    case decodingFailed
    case invalidBase64Image(field: String)
    case missingScanId
    case unsupportedSchemaVersion(String)
}

public struct ScanRecordExporter: Sendable {
    public init() {}

    public func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public func encode(_ record: ScanRecord) throws -> Data {
        do {
            return try makeEncoder().encode(record)
        } catch {
            throw ScanExportError.encodingFailed
        }
    }

    public func decode(from data: Data) throws -> ScanRecord {
        let record: ScanRecord
        do {
            record = try makeDecoder().decode(ScanRecord.self, from: data)
        } catch {
            throw ScanExportError.decodingFailed
        }
        try validate(record)
        return record
    }

    public func validate(_ record: ScanRecord) throws {
        guard !record.scanId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ScanExportError.missingScanId
        }
        guard record.schemaVersion.hasPrefix("1.") || record.schemaVersion.hasPrefix("2.") else {
            throw ScanExportError.unsupportedSchemaVersion(record.schemaVersion)
        }
        guard Data(base64Encoded: record.images.ambientROIImageBase64) != nil else {
            throw ScanExportError.invalidBase64Image(field: "ambient_roi_jpeg_base64")
        }
        guard Data(base64Encoded: record.images.flashROIImageBase64) != nil else {
            throw ScanExportError.invalidBase64Image(field: "flash_roi_jpeg_base64")
        }
    }

    public func defaultFilename(for record: ScanRecord) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = formatter.string(from: record.timestamp)
        let shortId = String(record.scanId.prefix(8))
        return "scan_\(stamp)_\(shortId).json"
    }
}
