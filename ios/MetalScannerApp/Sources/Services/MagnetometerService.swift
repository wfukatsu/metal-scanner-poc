import CoreMotion
import Foundation
import MetalScannerCore

/// Samples the iPhone magnetometer to capture an ambient baseline and a specimen-proximity reading (FR-05, AT-09).
/// Missing or failed readings always produce `nil` (JSON `null`) rather than `0`.
@MainActor
public final class MagnetometerService: ObservableObject {
    @Published public private(set) var isAvailable: Bool = false
    @Published public private(set) var baselineMicroTesla: Double? = nil
    @Published public private(set) var latestMicroTesla: Double? = nil
    @Published public private(set) var statusMessage: String = "磁気センサー未計測"
    @Published public private(set) var isSampling: Bool = false

    private let sampler = MagnetometerSampler()

    public init() {
        self.isAvailable = sampler.isAvailable
        if !isAvailable {
            self.statusMessage = "この端末では磁気センサーを利用できません（nullとして記録）"
        }
    }

    public func captureBaseline() async {
        guard sampler.isAvailable else {
            isAvailable = false
            baselineMicroTesla = nil
            statusMessage = "磁気センサー非対応のため基準値を取得できません"
            return
        }
        isSampling = true
        defer { isSampling = false }

        if let value = await sampler.sampleAverageMagnitude(durationSeconds: 0.6) {
            baselineMicroTesla = round2(value)
            statusMessage = String(format: "基準値: %.1f µT（試料から離れた状態で取得）", value)
        } else {
            baselineMicroTesla = nil
            statusMessage = "磁場基準値の取得に失敗しました"
        }
    }

    public func sampleForCurrentScan() async -> MagneticFieldReading {
        guard sampler.isAvailable else {
            isAvailable = false
            return .unavailable(reason: "磁気センサーが利用できません")
        }

        isSampling = true
        defer { isSampling = false }

        guard let specimenValue = await sampler.sampleAverageMagnitude(durationSeconds: 0.5) else {
            latestMicroTesla = nil
            statusMessage = "試料接近時の磁場取得に失敗しました"
            return MagneticFieldReading(
                status: .measurementFailed,
                baselineMicroTesla: baselineMicroTesla,
                specimenMicroTesla: nil,
                deltaMicroTesla: nil,
                note: "磁気センサーの読み取りに失敗しました"
            )
        }

        let roundedSpecimen = round2(specimenValue)
        latestMicroTesla = roundedSpecimen

        if let baseline = baselineMicroTesla {
            let delta = round2(abs(roundedSpecimen - baseline))
            statusMessage = String(format: "基準 %.1f µT / 計測 %.1f µT / 差 %.1f µT", baseline, roundedSpecimen, delta)
            return MagneticFieldReading(
                status: .measured,
                baselineMicroTesla: baseline,
                specimenMicroTesla: roundedSpecimen,
                deltaMicroTesla: delta,
                note: "参考特徴量（磁場差単独で材質は確定しません）"
            )
        } else {
            statusMessage = String(format: "計測値 %.1f µT（基準値未取得のため差分はnull）", roundedSpecimen)
            return MagneticFieldReading(
                status: .baselineOnly,
                baselineMicroTesla: nil,
                specimenMicroTesla: roundedSpecimen,
                deltaMicroTesla: nil,
                note: "磁場基準値が未取得のため、磁場差は未算出（null）です"
            )
        }
    }

    public func resetBaseline() {
        baselineMicroTesla = nil
        latestMicroTesla = nil
        statusMessage = isAvailable ? "磁気基準値をリセットしました" : "この端末では磁気センサーを利用できません"
    }

    private func round2(_ value: Double) -> Double {
        (value * 100.0).rounded() / 100.0
    }
}

/// Runs CoreMotion magnetometer sampling outside `@MainActor` so the Objective-C
/// callback closure executed on `OperationQueue` never triggers Swift 6 main-actor
/// isolation assertions (`dispatch_assert_queue`).
private final class MagnetometerSampler: @unchecked Sendable {
    private let motionManager = CMMotionManager()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.example.metalscanner.magnetometer"
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    var isAvailable: Bool {
        motionManager.isMagnetometerAvailable
    }

    func sampleAverageMagnitude(durationSeconds: TimeInterval) async -> Double? {
        guard motionManager.isMagnetometerAvailable else { return nil }
        motionManager.magnetometerUpdateInterval = 0.05

        return await withCheckedContinuation { continuation in
            let box = MagnetometerSampleBox()

            let finish: @Sendable () -> Void = { [weak self] in
                guard let collected = box.finishAndDrain() else { return }
                self?.motionManager.stopMagnetometerUpdates()
                if collected.isEmpty {
                    continuation.resume(returning: nil)
                } else {
                    let avg = collected.reduce(0.0, +) / Double(collected.count)
                    continuation.resume(returning: avg)
                }
            }

            motionManager.startMagnetometerUpdates(to: queue) { data, error in
                if error != nil {
                    finish()
                    return
                }
                if let field = data?.magneticField {
                    let magnitude = sqrt(field.x * field.x + field.y * field.y + field.z * field.z)
                    if magnitude.isFinite {
                        box.append(magnitude)
                    }
                }
            }

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + durationSeconds) {
                finish()
            }
        }
    }
}

private final class MagnetometerSampleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Double] = []
    private var finished = false

    func append(_ value: Double) {
        lock.withLock {
            if !finished {
                samples.append(value)
            }
        }
    }

    func finishAndDrain() -> [Double]? {
        lock.withLock {
            guard !finished else { return nil }
            finished = true
            return samples
        }
    }
}
