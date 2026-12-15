@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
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
}

/// Manages the rear camera live preview, best-effort exposure/WB/focus locking,
/// and sequential ambient + flash capture (FR-01, FR-02, FR-03, AT-02, AT-09).
@MainActor
public final class CameraCaptureService: NSObject, ObservableObject {
    public let session = AVCaptureSession()

    @Published public private(set) var permissionState: CameraPermissionState = .notDetermined
    @Published public private(set) var isSessionRunning: Bool = false
    @Published public private(set) var isFlashSupported: Bool = false
    @Published public private(set) var lastConstraints: [String] = []
    @Published public private(set) var setupErrorMessage: String? = nil

    private let sessionQueue = DispatchQueue(label: "com.example.metalscanner.camera.session")
    private let photoOutput = AVCapturePhotoOutput()
    private var videoDevice: AVCaptureDevice?
    private var isConfigured = false
    private var isCapturing = false
    private var activePhotoDelegate: SinglePhotoCaptureDelegate?

    private let featureExtractor = FeatureExtractor()

    public func refreshPermissionAndStartIfAuthorized() async {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            permissionState = .authorized
            await configureAndStartSession()
        case .notDetermined:
            permissionState = .notDetermined
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            permissionState = granted ? .authorized : .denied
            if granted {
                await configureAndStartSession()
            }
        case .denied:
            permissionState = .denied
        case .restricted:
            permissionState = .restricted
        @unknown default:
            permissionState = .denied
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

        let configResult: Result<(AVCaptureDevice, Bool), CameraCaptureError> = await withCheckedContinuation { continuation in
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
                    }
                    captureSession.commitConfiguration()
                    continuation.resume(returning: .success((device, device.hasFlash)))
                } catch {
                    captureSession.commitConfiguration()
                    continuation.resume(returning: .failure(.cameraUnavailable))
                }
            }
        }

        switch configResult {
        case .success(let (device, hasFlash)):
            self.videoDevice = device
            self.isFlashSupported = hasFlash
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
                self?.isSessionRunning = running
            }
        }
    }

    /// Captures two sequential frames (ambient then flash) while locking exposure, white balance,
    /// and focus to the greatest extent supported by the hardware (FR-02, FR-03).
    public func captureAmbientAndFlashPair(roi: ROIRectNormalized = .defaultCenter) async throws -> DualCaptureOutput {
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

        isCapturing = true
        defer {
            isCapturing = false
            unlockCameraParameters(device: device)
        }

        // 1. Lock exposure, WB, focus as much as possible and record any constraints (FR-03)
        let lockResult = lockCameraParameters(device: device)

        // 2. Capture ambient photo (flash OFF)
        let ambientData = try await captureSinglePhoto(flashMode: .off)

        // Small pause to keep hardware pipeline settled between shots
        try? await Task.sleep(nanoseconds: 120_000_000)

        // 3. Capture flash photo (flash ON if supported; record constraint if unsupported per AT-09)
        var constraints = lockResult.constraints
        let flashSupported = device.hasFlash && photoOutput.supportedFlashModes.contains(.on)
        let flashData: Data
        let flashFired: Bool

        if flashSupported {
            do {
                flashData = try await captureSinglePhoto(flashMode: .on)
                flashFired = true
            } catch {
                constraints.append("フラッシュ撮影に失敗したため再撮影が必要です。")
                throw error
            }
        } else {
            constraints.append("フラッシュ非対応端末のため、2枚目もフラッシュなしで撮影しました。")
            flashData = try await captureSinglePhoto(flashMode: .off)
            flashFired = false
        }

        let conditions = CaptureConditions(
            exposureLock: lockResult.exposureLock,
            whiteBalanceLock: lockResult.whiteBalanceLock,
            focusLock: lockResult.focusLock,
            flashSupported: flashSupported,
            flashFired: flashFired,
            constraints: constraints
        )
        self.lastConstraints = constraints

        // 4. Normalize orientation, crop central ROI, resize to bounded JPEG (NFR-03: send ROI only)
        let ambientROI = try extractNormalizedROI(from: ambientData, roi: roi)
        let flashROI = try extractNormalizedROI(from: flashData, roi: roi)

        return DualCaptureOutput(
            ambientROIImage: ambientROI.cgImage,
            flashROIImage: flashROI.cgImage,
            ambientROIJPegData: ambientROI.jpegData,
            flashROIJPegData: flashROI.jpegData,
            width: ambientROI.cgImage.width,
            height: ambientROI.cgImage.height,
            roi: roi,
            conditions: conditions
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

    private func captureSinglePhoto(flashMode: AVCaptureDevice.FlashMode) async throws -> Data {
        let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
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

private final class SinglePhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let completion: @Sendable (Result<Data, Error>) -> Void

    init(completion: @escaping @Sendable (Result<Data, Error>) -> Void) {
        self.completion = completion
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error {
            completion(.failure(CameraCaptureError.photoEncodingFailed(error.localizedDescription)))
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            completion(.failure(CameraCaptureError.photoEncodingFailed("空の画像データです")))
            return
        }
        completion(.success(data))
    }
}
