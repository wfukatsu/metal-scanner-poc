import MetalScannerCore
import SwiftUI

/// Unified History & JSON/CSV Export View across all 3 modes (COM-08, COM-09).
public struct HistoryListView: View {
    @ObservedObject var historyStore: RecordHistoryStore

    @State private var filterMode: ScannerMode = .identify
    @State private var csvURL: URL? = nil
    @State private var jsonURL: URL? = nil
    @State private var statusMessage: String? = nil

    public init(historyStore: RecordHistoryStore) {
        self.historyStore = historyStore
    }

    public var body: some View {
        VStack(spacing: 0) {
            Picker("モードフィルタ", selection: $filterMode) {
                ForEach(ScannerMode.allCases) { mode in
                    Text("\(mode.shortTitleJa) (\(count(for: mode)))").tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            if let msg = statusMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.bottom, 6)
            }

            List {
                switch filterMode {
                case .identify:
                    if historyStore.identifyScans.isEmpty {
                        ContentUnavailableView("材質識別の履歴がありません", systemImage: "camera.viewfinder")
                    } else {
                        ForEach(historyStore.identifyScans) { scan in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(scan.localResult.predictedClass.displayNameJa)
                                        .font(.headline)
                                    Spacer()
                                    Text(scan.timestamp.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text("ID: \(scan.scanId.prefix(12))... / 正解: \(scan.groundTruth.materialClass?.displayNameJa ?? "未確認") / 外部AI: \(scan.aiResult.predictedClass?.displayNameJa ?? scan.aiResult.status.rawValue)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button("JSON出力") {
                                    if let url = try? historyStore.exportIdentifyJSONFile(scan) {
                                        jsonURL = url
                                        statusMessage = "スキャンJSONを出力準備しました。"
                                    }
                                }
                                .font(.caption2.bold())
                            }
                            .swipeActions {
                                Button("削除", role: .destructive) {
                                    historyStore.deleteIdentifyScan(id: scan.scanId)
                                }
                            }
                        }
                    }

                case .measure:
                    if historyStore.measurements.isEmpty {
                        ContentUnavailableView("残量計測の履歴がありません", systemImage: "ruler")
                    } else {
                        ForEach(historyStore.measurements) { rec in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("\(rec.shapeType.displayNameJa) — \(rec.materialClass?.displayNameJa ?? "材質未確認")")
                                        .font(.headline)
                                    Spacer()
                                    Text(rec.status.displayNameJa)
                                        .font(.caption2.bold())
                                        .foregroundStyle(.secondary)
                                }
                                HStack {
                                    if let area = rec.areaM2 {
                                        Text("面積 \(QuantityCalculator.formatAreaM2(area))")
                                    }
                                    if let weight = rec.estimatedWeightKg {
                                        Text("重量 \(QuantityCalculator.formatWeightKg(weight))")
                                    } else if let minW = rec.weightRangeMinKg, let maxW = rec.weightRangeMaxKg {
                                        Text("\(QuantityCalculator.formatWeightKg(minW))〜\(QuantityCalculator.formatWeightKg(maxW))")
                                    }
                                    Spacer()
                                    Text(rec.timestamp.formatted(date: .abbreviated, time: .shortened))
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)

                                Button("JSON出力") {
                                    if let url = try? historyStore.exportMeasurementJSONFile(rec) {
                                        jsonURL = url
                                        statusMessage = "計測JSONを出力準備しました。"
                                    }
                                }
                                .font(.caption2.bold())
                            }
                            .swipeActions {
                                Button("削除", role: .destructive) {
                                    historyStore.deleteMeasurement(id: rec.measurementId)
                                }
                            }
                        }
                    }

                case .reuse:
                    if historyStore.reuseAssessments.isEmpty {
                        ContentUnavailableView("再利用判定の履歴がありません", systemImage: "square.grid.2x2")
                    } else {
                        ForEach(historyStore.reuseAssessments) { rec in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("\(rec.partName) — 候補 \(rec.candidateCount) 個")
                                        .font(.headline)
                                    Spacer()
                                    Text(rec.userDecision.displayNameJa)
                                        .font(.caption2.bold())
                                        .foregroundStyle(.secondary)
                                }
                                Text(String(format: "利用率 %.1f%% / 端材ID: %@... / %@", rec.utilizationPercent, String(rec.remnantMeasurementId.prefix(8)), rec.compatibilityStatus.displayNameJa))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button("JSON出力") {
                                    if let url = try? historyStore.exportReuseJSONFile(rec) {
                                        jsonURL = url
                                        statusMessage = "再利用判定JSONを出力準備しました。"
                                    }
                                }
                                .font(.caption2.bold())
                            }
                            .swipeActions {
                                Button("削除", role: .destructive) {
                                    historyStore.deleteReuseAssessment(id: rec.assessmentId)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)

            VStack(spacing: 8) {
                Divider()
                HStack(spacing: 10) {
                    if filterMode == .identify {
                        Button("CSV作成") {
                            if let url = try? historyStore.exportIdentifyCSVFile() {
                                csvURL = url
                                statusMessage = "材質識別CSVを作成しました。"
                            }
                        }
                        .font(.caption.bold())
                        .buttonStyle(.bordered)
                        .disabled(historyStore.identifyScans.isEmpty)

                        Button("評価用一括JSON") {
                            if let url = try? historyStore.exportAllIdentifyScansBatchJSONFile() {
                                jsonURL = url
                                let rawCount = historyStore.rawDatasetBundleCount()
                                statusMessage = "全\(historyStore.identifyScans.count)件の評価用バッチJSONを作成しました（RAW DNG保存フォルダ: \(rawCount)件）。"
                            }
                        }
                        .font(.caption.bold())
                        .buttonStyle(.bordered)
                        .disabled(historyStore.identifyScans.isEmpty)
                    } else if filterMode == .measure {
                        Button("残量計測CSV作成") {
                            if let url = try? historyStore.exportMeasurementsCSVFile() {
                                csvURL = url
                                statusMessage = "残量計測CSVを作成しました。"
                            }
                        }
                        .font(.caption.bold())
                        .buttonStyle(.bordered)
                        .disabled(historyStore.measurements.isEmpty)
                    }

                    if let csvURL {
                        ShareLink(item: csvURL) {
                            Label("CSV共有", systemImage: "square.and.arrow.up")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    if let jsonURL {
                        ShareLink(item: jsonURL) {
                            Label("JSON共有", systemImage: "square.and.arrow.up")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            .background(.ultraThinMaterial)
        }
        .navigationTitle("計測・識別履歴")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func count(for mode: ScannerMode) -> Int {
        switch mode {
        case .identify: return historyStore.identifyScans.count
        case .measure: return historyStore.measurements.count
        case .reuse: return historyStore.reuseAssessments.count
        }
    }
}
