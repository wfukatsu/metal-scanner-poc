import CoreMotion
import Foundation
import MetalScannerCore

/// Streams iPhone tilt angle relative to a horizontal specimen surface using `CMDeviceMotion.gravity`
/// to guide repeatable multi-angle BRDF captures (15° / 30° / 45°).
@MainActor
public final class DeviceAttitudeService: ObservableObject {
    @Published public private(set) var isAvailable: Bool = false
    @Published public private(set) var isMonitoring: Bool = false
    @Published public private(set) var currentTiltDeg: Double = 0.0

    private let monitor = AttitudeMotionMonitor()
    private let analyzer = MultiAngleBRDFAnalyzer()

    public init() {
        self.isAvailable = monitor.isAvailable
    }

    public func startMonitoring() {
        guard monitor.isAvailable, !isMonitoring else { return }
        isMonitoring = true
        let brdfAnalyzer = self.analyzer
        monitor.start { [weak self] gx, gy, gz in
            let tilt = brdfAnalyzer.tiltAngleFromHorizontalPlane(gx: gx, gy: gy, gz: gz)
            Task { @MainActor [weak self] in
                guard let self, self.isMonitoring else { return }
                self.currentTiltDeg = (tilt * 10.0).rounded() / 10.0
            }
        }
    }

    public func stopMonitoring() {
        guard isMonitoring else { return }
        isMonitoring = false
        monitor.stop()
    }

    public func isAligned(to target: StandardCaptureAngle, toleranceDeg: Double = 3.0) -> Bool {
        analyzer.isWithinAngleTolerance(
            measuredTiltDeg: currentTiltDeg,
            targetAngleDeg: target.rawValue,
            toleranceDeg: toleranceDeg
        )
    }
}

/// Non-MainActor CoreMotion wrapper isolating `OperationQueue` callbacks under Swift 6 concurrency.
private final class AttitudeMotionMonitor: @unchecked Sendable {
    private let motionManager = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.example.metalscanner.attitude"
        q.maxConcurrentOperationCount = 1
        return q
    }()

    var isAvailable: Bool {
        motionManager.isDeviceMotionAvailable
    }

    func start(onGravity: @escaping @Sendable (Double, Double, Double) -> Void) {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 0.05
        motionManager.startDeviceMotionUpdates(to: queue) { motion, _ in
            guard let g = motion?.gravity else { return }
            if g.x.isFinite && g.y.isFinite && g.z.isFinite {
                onGravity(g.x, g.y, g.z)
            }
        }
    }

    func stop() {
        motionManager.stopDeviceMotionUpdates()
    }
}
