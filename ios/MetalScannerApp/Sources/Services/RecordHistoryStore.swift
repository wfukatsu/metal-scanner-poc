import Foundation
import MetalScannerCore

/// Persistent on-device store for Identify scans, Remaining Quantity measurements,
/// and Reuse assessments (COM-08, COM-09, NFR-01, NFR-07).
@MainActor
public final class RecordHistoryStore: ObservableObject {
    @Published public private(set) var identifyScans: [ScanRecord] = []
    @Published public private(set) var measurements: [RemainingQuantityRecord] = []
    @Published public private(set) var reuseAssessments: [ReuseAssessmentRecord] = []

    private let baseDirectory: URL
    private let scanExporter = ScanRecordExporter()
    private let measurementExporter = MeasurementRecordExporter()
    private let csvExporter = CSVExporter()

    private let identifyFileURL: URL
    private let measurementsFileURL: URL
    private let reuseFileURL: URL

    public init(directory: URL? = nil) {
        let dir: URL
        if let custom = directory {
            dir = custom
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            dir = appSupport.appendingPathComponent("MetalScannerHistory", isDirectory: true)
        }
        self.baseDirectory = dir
        self.identifyFileURL = dir.appendingPathComponent("identify_scans.json")
        self.measurementsFileURL = dir.appendingPathComponent("measurements.json")
        self.reuseFileURL = dir.appendingPathComponent("reuse_assessments.json")

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        loadAll()
    }

    public func loadAll() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: identifyFileURL),
           let decoded = try? decoder.decode([ScanRecord].self, from: data) {
            identifyScans = decoded.sorted { $0.timestamp > $1.timestamp }
        }
        if let data = try? Data(contentsOf: measurementsFileURL),
           let decoded = try? decoder.decode([RemainingQuantityRecord].self, from: data) {
            measurements = decoded.sorted { $0.timestamp > $1.timestamp }
        }
        if let data = try? Data(contentsOf: reuseFileURL),
           let decoded = try? decoder.decode([ReuseAssessmentRecord].self, from: data) {
            reuseAssessments = decoded.sorted { $0.timestamp > $1.timestamp }
        }
    }

    public func saveIdentifyScan(_ record: ScanRecord) {
        if let idx = identifyScans.firstIndex(where: { $0.scanId == record.scanId }) {
            identifyScans[idx] = record
        } else {
            identifyScans.insert(record, at: 0)
        }
        persist(identifyScans, to: identifyFileURL)
    }

    public func deleteIdentifyScan(id: String) {
        identifyScans.removeAll { $0.scanId == id }
        persist(identifyScans, to: identifyFileURL)
    }

    public func saveMeasurement(_ record: RemainingQuantityRecord) {
        if let idx = measurements.firstIndex(where: { $0.measurementId == record.measurementId }) {
            measurements[idx] = record
        } else {
            measurements.insert(record, at: 0)
        }
        persist(measurements, to: measurementsFileURL)
    }

    public func deleteMeasurement(id: String) {
        measurements.removeAll { $0.measurementId == id }
        persist(measurements, to: measurementsFileURL)
    }

    public func saveReuseAssessment(_ record: ReuseAssessmentRecord) {
        if let idx = reuseAssessments.firstIndex(where: { $0.assessmentId == record.assessmentId }) {
            reuseAssessments[idx] = record
        } else {
            reuseAssessments.insert(record, at: 0)
        }
        persist(reuseAssessments, to: reuseFileURL)
    }

    public func deleteReuseAssessment(id: String) {
        reuseAssessments.removeAll { $0.assessmentId == id }
        persist(reuseAssessments, to: reuseFileURL)
    }

    public var savedRemnantPlates: [RemainingQuantityRecord] {
        measurements.filter { $0.shapeType == .steelPlate && $0.contourGeometry != nil }
    }

    public func exportIdentifyCSVFile() throws -> URL {
        let csv = csvExporter.exportIdentifyScansCSV(identifyScans)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("metal_scanner_identify_\(timestampStamp()).csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    public func exportMeasurementsCSVFile() throws -> URL {
        let csv = csvExporter.exportMeasurementsCSV(measurements)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("metal_scanner_measurements_\(timestampStamp()).csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    public func exportMeasurementJSONFile(_ record: RemainingQuantityRecord) throws -> URL {
        let data = try measurementExporter.encode(record)
        _ = try measurementExporter.decode(from: data)
        let filename = measurementExporter.defaultFilename(for: record)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        return url
    }

    public func exportIdentifyJSONFile(_ record: ScanRecord) throws -> URL {
        let data = try scanExporter.encode(record)
        _ = try scanExporter.decode(from: data)
        let filename = scanExporter.defaultFilename(for: record)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Exports all stored identify scans as a single JSON array directly consumable by `tools/evaluate_scans.py`.
    public func exportAllIdentifyScansBatchJSONFile() throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(identifyScans)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("metal_scanner_dataset_batch_\(timestampStamp()).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Returns the number of saved raw DNG + metadata dataset folders in `Documents/MetalScannerDatasets`.
    public func rawDatasetBundleCount() -> Int {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let root = docs.appendingPathComponent("MetalScannerDatasets", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
            return 0
        }
        return items.filter { $0.hasPrefix("scan_") }.count
    }

    public func exportReuseJSONFile(_ record: ReuseAssessmentRecord) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)
        let shortId = String(record.assessmentId.prefix(8))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("reuse_\(timestampStamp())_\(shortId).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    private func persist<T: Encodable>(_ items: [T], to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(items) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func timestampStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: Date())
    }
}
