@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import MetalScannerCore
import UIKit

public enum CameraPermissionState: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted
    case unavailable
}

public enum CameraCaptureError: LocalizedError, Sendable {
    case permissionDenied
    case cameraUnavailable
    case sessionNotRunning
    case captureInProgress
    case photoEncodingFailed(String)
    case roiCropFailed

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "カメラへのアクセスが拒否されています。設定アプリからカメラ権限を許可してください。"
        case .cameraUnavailable:
            return "背面カメラを利用できません（実機でお試しください）。"
        case .sessionNotRunning:
            return "カメラプレビューが起動していません。"
        case .captureInProgress:
            return "撮影処理を実行中です。"
        case .photoEncodingFailed(let detail):
            return "画像の取得に失敗しました: \(detail)"
        case .roiCropFailed:
            return "中央ROIの切り出しに失敗しました。"
        }
    }
}

public struct DualCaptureOutput: Sendable {
    public let ambientROIImage: CGImage
    public let flashROIImage: CGImage
    public let ambientROIJPegData: Data
    public let flashROIJPegData: Data
    public let width: Int
    public let height: Int
    public let roi: ROIRectNormalized
    public let conditions: CaptureConditions
    public let ambientDNGData: Data?
    public let flashDNGData: Data?
    public let ambientLinearROI: LinearRGBImageBuffer?
    public let flashLinearROI: LinearRGBImageBuffer?
    public let ambientExposureMeta: RawExposureMetadata?
    public let flashExposureMeta: RawExposureMetadata?
}

public struct FullFrameCaptureOutput: Sendable {
    public let cgImage: CGImage
    public let jpegData: Data
    public let width: Int
    public let height: Int
}

/// Manages the rear camera live preview, best-effort exposure/WB/focus locking,
/// and sequential ambient + flash capture (FR-01, FR-02, FR-03, AT-02, AT-09).
@MainActor
public final class CameraCaptureService: NSObject, ObservableObject {
    public let session = AVCaptureSession()
    /// Single shared preview layer attached once to `session` so switching modes/tabs
    /// only reparents a `CALayer` (<0.1ms) without stalling AVFoundation on the main thread.
    public let previewLayer: AVCaptureVideoPreviewLayer

    @Published public private(set) var permissionState: CameraPermissionState = .notDetermined
    @Published public private(set) var isSessionRunning: Bool = false
    @Published public private(set) var isFlashSupported: Bool = false
    @Published public private(set) var isBayerRAWSupported: Bool = false
    @Published public var preferBayerRAWCapture: Bool = true
    @Published public var preferredIlluminationMode: IlluminationMode = .torchPulse
    @Published public private(set) var zoomFactor: CGFloat = 1.0
    @Published public private(set) var lastTorchLevel: Float = 0.20
    @Published public private(set) var lastConstraints: [String] = []
    @Published public private(set) var setupErrorMessage: String? = nil

    /// Updates software/sensor-crop zoom factor (`1.0...4.0`) without mutating `device.videoZoomFactor`.
    /// Keeping hardware `videoZoomFactor == 1.0` ensures iOS AVFoundation always permits Bayer RAW DNG capture.
    public func setZoomFactor(_ target: CGFloat) {
        zoomFactor = max(1.0, min(target, 4.0))
    }

    public override init() {
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        self.previewLayer = layer
        super.init()
    }

    private let sessionQueue = DispatchQueue(label: "com.example.metalscanner.camera.session")
    private let videoOutputQueue = DispatchQueue(label: "com.example.metalscanner.camera.video", qos: .utility)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let liveFrameDelegate = LiveVideoFrameDelegate()
    private var videoDevice: AVCaptureDevice?
    private var isConfigured = false
    private var isCapturing = false
    private var activePhotoDelegate: SinglePhotoCaptureDelegate?
    private var activeRawPairDelegate: PairedRawPhotoCaptureDelegate?
    private var bayerRawPixelFormat: OSType?

    private let featureExtractor = FeatureExtractor()

    /// Configures a throttled central-ROI frame callback for real-time live preview inference.
    public func setLiveFrameHandler(
        roi: ROIRectNormalized = .defaultCenter,
        minInterval: TimeInterval = 0.45,
        handler: (@Sendable (CGImage) -> Void)?
    ) {
        liveFrameDelegate.configure(roi: roi, minInterval: minInterval, handler: handler)
    }

    public func setLiveFrameStreamingPaused(_ paused: Bool) {
        liveFrameDelegate.setUserPaused(paused)
    }

    public func refreshPermissionAndStartIfAuthorized() async {
        // Fast path: already authorized, configured, and running — avoid redundant queue hops or SwiftUI publishes.
        if permissionState == .authorized && isConfigured && isSessionRunning {
            return
        }

        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            if permissionState != .authorized {
                permissionState = .authorized
            }
            await configureAndStartSession()
        case .notDetermined:
            if permissionState != .notDetermined {
                permissionState = .notDetermined
            }
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            permissionState = granted ? .authorized : .denied
            if granted {
                await configureAndStartSession()
            }
        case .denied:
            if permissionState != .denied { permissionState = .denied }
        case .restricted:
            if permissionState != .restricted { permissionState = .restricted }
        @unknown default:
            if permissionState != .denied { permissionState = .denied }
        }
    }

    public func stopSession() {
        let captureSession = session
        sessionQueue.async {
            if captureSession.isRunning {
                captureSession.stopRunning()
            }
        }
        isSessionRunning = false
    }

    private func configureAndStartSession() async {
        if isConfigured {
            startSessionIfNeeded()
            return
        }

        let captureSession = session
        let output = photoOutput
        let videoOut = videoOutput
        let frameDelegate = liveFrameDelegate
        let videoQueue = videoOutputQueue

        let configResult: Result<(AVCaptureDevice, Bool, OSType?), CameraCaptureError> = await withCheckedContinuation { continuation in
            sessionQueue.async {
                captureSession.beginConfiguration()
                captureSession.sessionPreset = .photo

                guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                    ?? AVCaptureDevice.default(for: .video) else {
                    captureSession.commitConfiguration()
                    continuation.resume(returning: .failure(.cameraUnavailable))
                    return
                }

                do {
                    let input = try AVCaptureDeviceInput(device: device)
                    if captureSession.canAddInput(input) {
                        captureSession.addInput(input)
                    } else {
                        captureSession.commitConfiguration()
                        continuation.resume(returning: .failure(.cameraUnavailable))
                        return
                    }

                    if captureSession.canAddOutput(output) {
                        captureSession.addOutput(output)
                        output.maxPhotoQualityPrioritization = .balanced
                        // Explicitly disable Apple ProRAW so Bayer RAW bypasses Deep Fusion / Smart HDR tone mapping
                        if output.isAppleProRAWSupported {
                            output.isAppleProRAWEnabled = false
                        }
                    }

                    if captureSession.canAddOutput(videoOut) {
                        videoOut.alwaysDiscardsLateVideoFrames = true
                        videoOut.videoSettings = [
                            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                        ]
                        videoOut.setSampleBufferDelegate(frameDelegate, queue: videoQueue)
                        captureSession.addOutput(videoOut)
                        if let conn = videoOut.connection(with: .video),
                           conn.isVideoRotationAngleSupported(90) {
                            conn.videoRotationAngle = 90
                        }
                    }

                    captureSession.commitConfiguration()
                    let bayerFormat = output.availableRawPhotoPixelFormatTypes.first {
                        AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
                    }
                    continuation.resume(returning: .success((device, device.hasFlash, bayerFormat)))
                } catch {
                    captureSession.commitConfiguration()
                    continuation.resume(returning: .failure(.cameraUnavailable))
                }
            }
        }

        switch configResult {
        case .success(let (device, hasFlash, bayerFormat)):
            self.videoDevice = device
            self.isFlashSupported = hasFlash
            self.bayerRawPixelFormat = bayerFormat
            self.isBayerRAWSupported = (bayerFormat != nil)
            self.isConfigured = true
            self.setupErrorMessage = nil
            if !hasFlash {
                self.lastConstraints = ["この端末は背面フラッシュ非対応のため、フラッシュあり撮影は通常光フォールバックで記録されます。"]
            }
            startSessionIfNeeded()
        case .failure(let error):
            self.permissionState = .unavailable
            self.setupErrorMessage = error.localizedDescription
        }
    }

    private func startSessionIfNeeded() {
        let captureSession = session
        sessionQueue.async { [weak self] in
            if !captureSession.isRunning {
                captureSession.startRunning()
            }
            let running = captureSession.isRunning
            Task { @MainActor [weak self] in
                guard let self, self.isSessionRunning != running else { return }
                self.isSessionRunning = running
            }
        }
    }

    /// Captures two sequential frames (ambient then flash/torch) while locking exposure, white balance,
    /// and focus to the greatest extent supported by the hardware (FR-02, FR-03, Issue #1).
    /// When Bayer RAW is supported and enabled, captures paired DNG + JPEG and decodes linear ROI buffers.
    public func captureAmbientAndFlashPair(
        roi: ROIRectNormalized = .defaultCenter,
        illuminationMode: IlluminationMode? = nil
    ) async throws -> DualCaptureOutput {
        guard permissionState == .authorized else {
            throw CameraCaptureError.permissionDenied
        }
        guard let device = videoDevice, isConfigured else {
            throw CameraCaptureError.cameraUnavailable
        }
        guard isSessionRunning else {
            throw CameraCaptureError.sessionNotRunning
        }
        guard !isCapturing else {
            throw CameraCaptureError.captureInProgress
        }

        let requestedMode = illuminationMode ?? preferredIlluminationMode
        isCapturing = true
        liveFrameDelegate.setCaptureSuspended(true)
        defer {
            isCapturing = false
            liveFrameDelegate.setCaptureSuspended(false)
            setTorch(device: device, enabled: false)
            unlockCameraParameters(device: device)
        }

        // 1. Lock exposure, WB, focus as much as possible and record any constraints (FR-03)
        let lockResult = lockCameraParameters(device: device)
        let useRaw = preferBayerRAWCapture && bayerRawPixelFormat != nil
        let effectiveZoom = Double(max(1.0, zoomFactor))
        let sensorROI = roi.scaledForUncroppedSensor(zoomFactor: effectiveZoom)

        // 2. Capture ambient photo (flash OFF)
        let ambientCapture = try await capturePhotoWithOptionalRAW(
            flashMode: .off,
            device: device,
            illuminationMode: .ambientOnly,
            useBayerRAW: useRaw
        )
        let ambientLinear = ambientCapture.rawDNGData.flatMap { decodeLinearROIFromDNG($0, roi: sensorROI) }
        let radiometricProcessor = RawRadiometricProcessor()
        let ambientLinStats = ambientLinear.flatMap { try? radiometricProcessor.computeLinearStats(from: $0) }

        // Small pause to keep hardware pipeline settled between shots
        try? await Task.sleep(nanoseconds: 120_000_000)

        // 3. Capture active-illumination photo (True Tone flash OR adaptive-level short torch pulse)
        var constraints = lockResult.constraints
        let flashSupported = device.hasFlash && photoOutput.supportedFlashModes.contains(.on)
        let torchSupported = device.hasTorch && device.isTorchModeSupported(.on)
        var flashCapture: CapturedFrameBundle
        var flashLinear: LinearRGBImageBuffer? = nil
        let flashFired: Bool
        let actualMode: IlluminationMode

        if requestedMode == .torchPulse && torchSupported && device.isTorchAvailable {
            let initialLevel: Float = 0.20
            let torchOn = setTorch(device: device, enabled: true, level: initialLevel)
            if torchOn {
                defer { setTorch(device: device, enabled: false) }
                // Allow LED current & intensity to stabilize (~180ms) before shutter
                try? await Task.sleep(nanoseconds: 180_000_000)
                var chosenLevel = initialLevel
                flashCapture = try await capturePhotoWithOptionalRAW(
                    flashMode: .off,
                    device: device,
                    illuminationMode: .torchPulse,
                    useBayerRAW: useRaw
                )
                setTorch(device: device, enabled: false)

                flashLinear = flashCapture.rawDNGData.flatMap { decodeLinearROIFromDNG($0, roi: sensorROI) }
                if let flLin = flashLinear,
                   let flStats = try? radiometricProcessor.computeLinearStats(from: flLin) {
                    let eta: Double? = ambientLinStats.map { amb in
                        radiometricProcessor.computeLinearFlashDelta(
                            ambientStats: amb,
                            flashStats: flStats,
                            ambientMeta: ambientCapture.exposureMeta,
                            flashMeta: flashCapture.exposureMeta
                        ).flashContributionRatio
                    }
                    if let retryLevel = radiometricProcessor.recommendedRetryTorchLevel(
                        currentLevel: initialLevel,
                        flashClippedRatio: flStats.clippedRatio,
                        flashContributionRatio: eta
                    ) {
                        // Retry once with stepped-down (or boosted) Torch level under the exact same locked exposure
                        if setTorch(device: device, enabled: true, level: retryLevel) {
                            try? await Task.sleep(nanoseconds: 180_000_000)
                            let retryCapture = try await capturePhotoWithOptionalRAW(
                                flashMode: .off,
                                device: device,
                                illuminationMode: .torchPulse,
                                useBayerRAW: useRaw
                            )
                            setTorch(device: device, enabled: false)
                            flashCapture = retryCapture
                            flashLinear = retryCapture.rawDNGData.flatMap { decodeLinearROIFromDNG($0, roi: sensorROI) }
                            chosenLevel = retryLevel
                        }
                    }
                }
                lastTorchLevel = chosenLevel
                flashFired = true
                actualMode = .torchPulse
            } else {
                constraints.append("Torch パルス点灯に失敗したため、通常光フォールバックで撮影しました。")
                flashCapture = try await capturePhotoWithOptionalRAW(
                    flashMode: .off,
                    device: device,
                    illuminationMode: .ambientOnly,
                    useBayerRAW: useRaw
                )
                flashLinear = flashCapture.rawDNGData.flatMap { decodeLinearROIFromDNG($0, roi: sensorROI) }
                flashFired = false
                actualMode = .ambientOnly
            }
        } else if requestedMode != .ambientOnly && flashSupported && device.isFlashAvailable {
            do {
                flashCapture = try await capturePhotoWithOptionalRAW(
                    flashMode: .on,
                    device: device,
                    illuminationMode: .trueToneFlash,
                    useBayerRAW: useRaw
                )
                flashLinear = flashCapture.rawDNGData.flatMap { decodeLinearROIFromDNG($0, roi: sensorROI) }
                flashFired = true
                actualMode = .trueToneFlash
            } catch {
                constraints.append("フラッシュ撮影に失敗したため再撮影が必要です。")
                throw error
            }
        } else {
            if !flashSupported {
                constraints.append("フラッシュ非対応端末のため、2枚目もフラッシュなしで撮影しました。")
            } else if requestedMode != .ambientOnly {
                constraints.append("フラッシュが一時的に利用不可（発熱等）のため、2枚目もフラッシュなしで撮影しました。")
            }
            flashCapture = try await capturePhotoWithOptionalRAW(
                flashMode: .off,
                device: device,
                illuminationMode: .ambientOnly,
                useBayerRAW: useRaw
            )
            flashLinear = flashCapture.rawDNGData.flatMap { decodeLinearROIFromDNG($0, roi: sensorROI) }
            flashFired = false
            actualMode = .ambientOnly
        }

        let capturedRAW = (ambientCapture.rawDNGData != nil && flashCapture.rawDNGData != nil)
        if useRaw && !capturedRAW {
            constraints.append("Bayer RAW 取得にフォールバックが発生したため、JPEG 統計のみを使用しました。")
        }

        let conditions = CaptureConditions(
            exposureLock: lockResult.exposureLock,
            whiteBalanceLock: lockResult.whiteBalanceLock,
            focusLock: lockResult.focusLock,
            flashSupported: flashSupported,
            flashFired: flashFired,
            constraints: constraints,
            illuminationMode: actualMode,
            capturedBayerRAW: capturedRAW,
            ambientExposure: ambientCapture.exposureMeta,
            flashExposure: flashCapture.exposureMeta
        )
        self.lastConstraints = constraints

        // 4. Normalize orientation, crop central ROI, resize to bounded JPEG (NFR-03: send ROI only)
        // Because hardware `videoZoomFactor` stays 1.0 for Bayer RAW compatibility, both JPEG and DNG use `sensorROI`.
        let ambientROI = try extractNormalizedROI(from: ambientCapture.jpegData, roi: sensorROI)
        let flashROI = try extractNormalizedROI(from: flashCapture.jpegData, roi: sensorROI)

        return DualCaptureOutput(
            ambientROIImage: ambientROI.cgImage,
            flashROIImage: flashROI.cgImage,
            ambientROIJPegData: ambientROI.jpegData,
            flashROIJPegData: flashROI.jpegData,
            width: ambientROI.cgImage.width,
            height: ambientROI.cgImage.height,
            roi: sensorROI,
            conditions: conditions,
            ambientDNGData: ambientCapture.rawDNGData,
            flashDNGData: flashCapture.rawDNGData,
            ambientLinearROI: ambientLinear,
            flashLinearROI: flashLinear,
            ambientExposureMeta: ambientCapture.exposureMeta,
            flashExposureMeta: flashCapture.exposureMeta
        )
    }

    /// Captures a single full-frame ambient photo for Remaining Quantity Measurement mode (COM-03).
    public func captureFullFramePhoto(maxDimension: Int = 1280) async throws -> FullFrameCaptureOutput {
        guard permissionState == .authorized else {
            throw CameraCaptureError.permissionDenied
        }
        guard isConfigured else {
            throw CameraCaptureError.cameraUnavailable
        }
        guard isSessionRunning else {
            throw CameraCaptureError.sessionNotRunning
        }
        guard !isCapturing else {
            throw CameraCaptureError.captureInProgress
        }

        isCapturing = true
        liveFrameDelegate.setCaptureSuspended(true)
        defer {
            isCapturing = false
            liveFrameDelegate.setCaptureSuspended(false)
        }

        let rawData = try await captureSinglePhoto(flashMode: .off)
        guard let uiImage = UIImage(data: rawData),
              let uprightCG = renderUprightCGImage(uiImage) else {
            throw CameraCaptureError.photoEncodingFailed("JPEGのデコードに失敗しました")
        }
        let resized = resizeIfNeeded(uprightCG, maxDimension: maxDimension) ?? uprightCG
        guard let jpeg = UIImage(cgImage: resized).jpegData(compressionQuality: 0.85) else {
            throw CameraCaptureError.photoEncodingFailed("フルフレームJPEGのエンコードに失敗しました")
        }
        return FullFrameCaptureOutput(
            cgImage: resized,
            jpegData: jpeg,
            width: resized.width,
            height: resized.height
        )
    }

    private struct LockReport {
        let exposureLock: ParameterLockState
        let whiteBalanceLock: ParameterLockState
        let focusLock: ParameterLockState
        let constraints: [String]
    }

    private func lockCameraParameters(device: AVCaptureDevice) -> LockReport {
        var exposure: ParameterLockState = .unlocked
        var wb: ParameterLockState = .unlocked
        var focus: ParameterLockState = .unlocked
        var constraints: [String] = []

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            if device.isExposureModeSupported(.locked) {
                device.exposureMode = .locked
                exposure = .locked
            } else {
                exposure = .unsupported
                constraints.append("露出固定（exposureMode = .locked）に非対応です。")
            }

            if device.isWhiteBalanceModeSupported(.locked) {
                device.whiteBalanceMode = .locked
                wb = .locked
            } else {
                wb = .unsupported
                constraints.append("ホワイトバランス固定（whiteBalanceMode = .locked）に非対応です。")
            }

            if device.isFocusModeSupported(.locked) {
                device.focusMode = .locked
                focus = .locked
            } else {
                focus = .unsupported
                constraints.append("フォーカス固定（focusMode = .locked）に非対応です。")
            }
        } catch {
            exposure = .failed
            wb = .failed
            focus = .failed
            constraints.append("カメラ撮影パラメータの固定に失敗しました（自動設定で継続）。")
        }

        return LockReport(
            exposureLock: exposure,
            whiteBalanceLock: wb,
            focusLock: focus,
            constraints: constraints
        )
    }

    private func unlockCameraParameters(device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
        } catch {
            // Best-effort restore
        }
    }

    private struct CapturedFrameBundle: Sendable {
        let jpegData: Data
        let rawDNGData: Data?
        let exposureMeta: RawExposureMetadata
    }

    @discardableResult
    private func setTorch(device: AVCaptureDevice, enabled: Bool, level: Float = 0.20) -> Bool {
        guard device.hasTorch else { return false }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if enabled {
                guard device.isTorchModeSupported(.on) else { return false }
                let clamped = max(0.01, min(level, AVCaptureDevice.maxAvailableTorchLevel))
                try device.setTorchModeOn(level: clamped)
            } else if device.isTorchModeSupported(.off) {
                device.torchMode = .off
            }
            return true
        } catch {
            return false
        }
    }

    private func capturePhotoWithOptionalRAW(
        flashMode: AVCaptureDevice.FlashMode,
        device: AVCaptureDevice,
        illuminationMode: IlluminationMode,
        useBayerRAW: Bool
    ) async throws -> CapturedFrameBundle {
        let fallbackDuration = CMTimeGetSeconds(device.exposureDuration)
        let fallbackISO = Double(device.iso)
        let lensPos = Double(device.lensPosition)
        let gains = device.deviceWhiteBalanceGains
        let wbArray = [Double(gains.redGain), Double(gains.greenGain), Double(gains.blueGain)]

        let liveRawFormat = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
            AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
        })
        if useBayerRAW, let rawFormat = liveRawFormat, device.videoZoomFactor <= 1.001 {
            let settings = AVCapturePhotoSettings(
                rawPixelFormatType: rawFormat,
                processedFormat: [AVVideoCodecKey: AVVideoCodecType.jpeg]
            )
            // AVFoundation strictly requires `.speed` for Bayer RAW (`.balanced`/`.quality` throw NSInvalidArgumentException)
            settings.photoQualityPrioritization = .speed
            if photoOutput.supportedFlashModes.contains(flashMode) {
                settings.flashMode = flashMode
            } else {
                settings.flashMode = .off
            }

            let pair: (jpeg: Data, raw: Data?) = try await withCheckedThrowingContinuation { continuation in
                let delegate = PairedRawPhotoCaptureDelegate { [weak self] result in
                    Task { @MainActor [weak self] in
                        self?.activeRawPairDelegate = nil
                        continuation.resume(with: result)
                    }
                }
                self.activeRawPairDelegate = delegate
                self.photoOutput.capturePhoto(with: settings, delegate: delegate)
            }

            let meta = extractRawMetadata(
                from: pair.raw ?? pair.jpeg,
                fallbackDuration: fallbackDuration,
                fallbackISO: fallbackISO,
                lensPosition: lensPos,
                wbGains: wbArray,
                illuminationMode: illuminationMode,
                isBayerRAW: pair.raw != nil
            )
            return CapturedFrameBundle(jpegData: pair.jpeg, rawDNGData: pair.raw, exposureMeta: meta)
        } else {
            let jpeg = try await captureSinglePhoto(flashMode: flashMode)
            let meta = extractRawMetadata(
                from: jpeg,
                fallbackDuration: fallbackDuration,
                fallbackISO: fallbackISO,
                lensPosition: lensPos,
                wbGains: wbArray,
                illuminationMode: illuminationMode,
                isBayerRAW: false
            )
            return CapturedFrameBundle(jpegData: jpeg, rawDNGData: nil, exposureMeta: meta)
        }
    }

    /// Decodes a Bayer RAW DNG into a scene-referred linear RGB ROI buffer.
    /// Priority 1: Direct demosaic-free 2x2 Bayer super-pixel parsing via `DNGDirectBayerParser` (exact photon linearity).
    /// Priority 2 (fallback for lossless-JPEG compressed DNGs): `CIRAWFilter` with all tone/gamut/NR curves disabled.
    public func decodeLinearROIFromDNG(
        _ dngData: Data,
        roi: ROIRectNormalized,
        maxDimension: Int = 256
    ) -> LinearRGBImageBuffer? {
        if let bayerBuffer = try? DNGDirectBayerParser().parseBayerBuffer(from: dngData),
           let directLinear = try? BayerLinearizer().superPixelLinearize(buffer: bayerBuffer, roi: roi) {
            return directLinear
        }

        guard let rawFilter = CIRAWFilter(imageData: dngData, identifierHint: nil) else {
            return nil
        }
        rawFilter.boostAmount = 0.0
        rawFilter.boostShadowAmount = 0.0
        if rawFilter.isLocalToneMapSupported {
            rawFilter.localToneMapAmount = 0.0
        }
        rawFilter.isGamutMappingEnabled = false
        rawFilter.luminanceNoiseReductionAmount = 0.0
        rawFilter.colorNoiseReductionAmount = 0.0
        rawFilter.sharpnessAmount = 0.0
        rawFilter.exposure = 0.0
        rawFilter.baselineExposure = 0.0
        // Lock CIRAWFilter white balance to a constant D55 reference so per-shot Auto-WB (`AsShotNeutral`)
        // never shifts linear RGB channel gains across different backgrounds (warm wood vs dark steel).
        rawFilter.neutralTemperature = 5500.0
        rawFilter.neutralTint = 0.0

        guard let outputImage = rawFilter.outputImage else { return nil }
        let extent = outputImage.extent
        guard extent.width > 8, extent.height > 8 else { return nil }

        // Flip top-left normalized ROI to CIImage bottom-left origin
        let cropRect = CGRect(
            x: extent.origin.x + extent.width * roi.x,
            y: extent.origin.y + extent.height * (1.0 - roi.y - roi.height),
            width: extent.width * roi.width,
            height: extent.height * roi.height
        ).intersection(extent).integral

        guard cropRect.width >= 4, cropRect.height >= 4 else { return nil }

        var cropped = outputImage.cropped(to: cropRect)
        let maxSide = max(cropRect.width, cropRect.height)
        if maxSide > Double(maxDimension) {
            let scale = Double(maxDimension) / Double(maxSide)
            cropped = cropped.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        let targetExtent = cropped.extent.integral
        let w = Int(targetExtent.width)
        let h = Int(targetExtent.height)
        guard w > 0, h > 0 else { return nil }

        guard let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { return nil }
        let ciContext = CIContext(options: [
            .workingColorSpace: linearSpace,
            .outputColorSpace: linearSpace,
            .useSoftwareRenderer: false
        ])

        var floatBytes = [Float](repeating: 0, count: w * h * 4)
        let rowBytes = w * 4 * MemoryLayout<Float>.size
        floatBytes.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            ciContext.render(
                cropped,
                toBitmap: base,
                rowBytes: rowBytes,
                bounds: targetExtent,
                format: .RGBAf,
                colorSpace: linearSpace
            )
        }
        return try? LinearRGBImageBuffer.fromLinearRGBAFloat(width: w, height: h, floats: floatBytes)
    }

    private func extractRawMetadata(
        from data: Data,
        fallbackDuration: Double,
        fallbackISO: Double,
        lensPosition: Double,
        wbGains: [Double],
        illuminationMode: IlluminationMode,
        isBayerRAW: Bool
    ) -> RawExposureMetadata {
        var duration = fallbackDuration
        var iso = fallbackISO
        var blackLevel: [Double] = [0, 0, 0, 0]
        var whiteLevel: Double = 16383.0
        var forwardMatrix1: [Double]? = nil
        var colorMatrix1: [Double]? = nil
        var asShotNeutral: [Double]? = nil

        if let src = CGImageSourceCreateWithData(data as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                if let exp = exif[kCGImagePropertyExifExposureTime] as? Double, exp > 0 {
                    duration = exp
                }
                if let isoArr = exif[kCGImagePropertyExifISOSpeedRatings] as? [Double], let first = isoArr.first, first > 0 {
                    iso = first
                }
            }
            if let dng = props[kCGImagePropertyDNGDictionary] as? [CFString: Any] {
                if let bl = dng[kCGImagePropertyDNGBlackLevel] as? [Double], !bl.isEmpty {
                    blackLevel = bl
                } else if let blScalar = dng[kCGImagePropertyDNGBlackLevel] as? Double {
                    blackLevel = [blScalar, blScalar, blScalar, blScalar]
                }
                if let wl = dng[kCGImagePropertyDNGWhiteLevel] as? Double, wl > 0 {
                    whiteLevel = wl
                } else if let wlArr = dng[kCGImagePropertyDNGWhiteLevel] as? [Double], let first = wlArr.first, first > 0 {
                    whiteLevel = first
                }
                if let fm = dng[kCGImagePropertyDNGForwardMatrix1] as? [Double], fm.count == 9 {
                    forwardMatrix1 = fm
                }
                if let cm = dng[kCGImagePropertyDNGColorMatrix1] as? [Double], cm.count == 9 {
                    colorMatrix1 = cm
                }
                if let neutral = dng[kCGImagePropertyDNGAsShotNeutral] as? [Double], neutral.count == 3 {
                    asShotNeutral = neutral
                }
            }
        }

        return RawExposureMetadata(
            exposureDurationSeconds: duration,
            iso: iso,
            lensPosition: lensPosition,
            whiteBalanceGains: wbGains,
            blackLevel: blackLevel,
            whiteLevel: whiteLevel,
            illuminationMode: illuminationMode,
            isBayerRAW: isBayerRAW,
            forwardMatrix1: forwardMatrix1,
            colorMatrix1: colorMatrix1,
            asShotNeutral: asShotNeutral
        )
    }

    private func captureSinglePhoto(flashMode: AVCaptureDevice.FlashMode) async throws -> Data {
        let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        settings.photoQualityPrioritization = .balanced
        if photoOutput.supportedFlashModes.contains(flashMode) {
            settings.flashMode = flashMode
        } else {
            settings.flashMode = .off
        }

        return try await withCheckedThrowingContinuation { continuation in
            let delegate = SinglePhotoCaptureDelegate { [weak self] result in
                Task { @MainActor [weak self] in
                    self?.activePhotoDelegate = nil
                    continuation.resume(with: result)
                }
            }
            self.activePhotoDelegate = delegate
            self.photoOutput.capturePhoto(with: settings, delegate: delegate)
        }
    }

    private func extractNormalizedROI(
        from jpegData: Data,
        roi: ROIRectNormalized,
        maxROIDimension: Int = 512
    ) throws -> (cgImage: CGImage, jpegData: Data) {
        guard let uiImage = UIImage(data: jpegData),
              let uprightCG = renderUprightCGImage(uiImage) else {
            throw CameraCaptureError.photoEncodingFailed("JPEGのデコードに失敗しました")
        }

        guard let cropped = featureExtractor.cropROI(from: uprightCG, roi: roi) else {
            throw CameraCaptureError.roiCropFailed
        }

        let resized = resizeIfNeeded(cropped, maxDimension: maxROIDimension) ?? cropped
        let roiUIImage = UIImage(cgImage: resized)
        guard let roiJPEG = roiUIImage.jpegData(compressionQuality: 0.85) else {
            throw CameraCaptureError.photoEncodingFailed("ROIのJPEGエンコードに失敗しました")
        }
        return (resized, roiJPEG)
    }

    private func renderUprightCGImage(_ image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cg = image.cgImage {
            return cg
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        let normalized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        return normalized.cgImage
    }

    private func resizeIfNeeded(_ image: CGImage, maxDimension: Int) -> CGImage? {
        let maxSide = max(image.width, image.height)
        guard maxSide > maxDimension else { return image }
        let scale = Double(maxDimension) / Double(maxSide)
        let newW = max(1, Int((Double(image.width) * scale).rounded()))
        let newH = max(1, Int((Double(image.height) * scale).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return context.makeImage()
    }
}

private final class PairedRawPhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var jpegData: Data?
    private var rawDNGData: Data?
    private var firstError: Error?
    private var didComplete = false
    private let completion: @Sendable (Result<(jpeg: Data, raw: Data?), Error>) -> Void

    init(completion: @escaping @Sendable (Result<(jpeg: Data, raw: Data?), Error>) -> Void) {
        self.completion = completion
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        lock.withLock {
            if let error {
                if firstError == nil { firstError = error }
                return
            }
            guard let data = photo.fileDataRepresentation() else { return }
            if photo.isRawPhoto {
                rawDNGData = data
            } else {
                jpegData = data
            }
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        let outcome: Result<(jpeg: Data, raw: Data?), Error>? = lock.withLock {
            guard !didComplete else { return nil }
            didComplete = true
            if let err = error ?? firstError {
                return .failure(CameraCaptureError.photoEncodingFailed(err.localizedDescription))
            }
            guard let jpeg = jpegData else {
                return .failure(CameraCaptureError.photoEncodingFailed("JPEG画像データが取得できませんでした"))
            }
            return .success((jpeg: jpeg, raw: rawDNGData))
        }
        if let outcome {
            completion(outcome)
        }
    }
}

private final class SinglePhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var didComplete = false
    private let completion: @Sendable (Result<Data, Error>) -> Void

    init(completion: @escaping @Sendable (Result<Data, Error>) -> Void) {
        self.completion = completion
    }

    private func completeOnce(_ result: Result<Data, Error>) {
        let shouldCall: Bool = lock.withLock {
            guard !didComplete else { return false }
            didComplete = true
            return true
        }
        if shouldCall {
            completion(result)
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error {
            completeOnce(.failure(CameraCaptureError.photoEncodingFailed(error.localizedDescription)))
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            completeOnce(.failure(CameraCaptureError.photoEncodingFailed("空の画像データです")))
            return
        }
        completeOnce(.success(data))
    }
}

/// Non-MainActor `AVCaptureVideoDataOutputSampleBufferDelegate` that throttles camera frames,
/// crops the central ROI, and delivers compact upright `CGImage` frames for live NPU/optical estimation.
private final class LiveVideoFrameDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var roi: ROIRectNormalized = .defaultCenter
    private var minInterval: TimeInterval = 0.45
    private var lastEmitTime: CFAbsoluteTime = 0
    private var isUserPaused: Bool = false
    private var isCaptureSuspended: Bool = false
    private var handler: (@Sendable (CGImage) -> Void)?

    func configure(
        roi: ROIRectNormalized,
        minInterval: TimeInterval,
        handler: (@Sendable (CGImage) -> Void)?
    ) {
        lock.withLock {
            self.roi = roi
            self.minInterval = max(0.15, minInterval)
            self.handler = handler
        }
    }

    func setUserPaused(_ paused: Bool) {
        lock.withLock {
            self.isUserPaused = paused
        }
    }

    func setCaptureSuspended(_ suspended: Bool) {
        lock.withLock {
            self.isCaptureSuspended = suspended
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        let snapshot: (ROIRectNormalized, (@Sendable (CGImage) -> Void))? = lock.withLock {
            guard !isUserPaused, !isCaptureSuspended, let handler else {
                return nil
            }
            guard (now - lastEmitTime) >= minInterval else {
                return nil
            }
            lastEmitTime = now
            return (roi, handler)
        }

        guard let (activeROI, callback) = snapshot,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        let fullImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = fullImage.extent
        guard extent.width > 8, extent.height > 8 else { return }

        // CIImage uses bottom-left origin; flip Y from top-left normalized ROI.
        let cropRect = CGRect(
            x: extent.origin.x + extent.width * activeROI.x,
            y: extent.origin.y + extent.height * (1.0 - activeROI.y - activeROI.height),
            width: extent.width * activeROI.width,
            height: extent.height * activeROI.height
        ).intersection(extent).integral

        guard cropRect.width > 4, cropRect.height > 4 else { return }

        var cropped = fullImage.cropped(to: cropRect)
        let maxSide = max(cropRect.width, cropRect.height)
        if maxSide > 256.0 {
            let scale = 256.0 / maxSide
            cropped = cropped.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        guard let cgImage = ciContext.createCGImage(cropped, from: cropped.extent) else {
            return
        }
        callback(cgImage)
    }
}
