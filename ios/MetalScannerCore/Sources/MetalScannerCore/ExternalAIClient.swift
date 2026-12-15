import Foundation

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTPTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, httpResponse)
    }
}

public struct ExternalAIAnalyzeRequestPayload: Codable, Equatable, Sendable {
    public let schemaVersion: String
    public let scanId: String
    public let ambientROIImageBase64: String
    public let flashROIImageBase64: String
    public let features: FeatureSet
    public let captureConditions: CaptureConditions

    public init(scan: ScanRecord) {
        self.schemaVersion = scan.schemaVersion
        self.scanId = scan.scanId
        self.ambientROIImageBase64 = scan.images.ambientROIImageBase64
        self.flashROIImageBase64 = scan.images.flashROIImageBase64
        self.features = scan.features
        self.captureConditions = scan.captureConditions
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case scanId = "scan_id"
        case ambientROIImageBase64 = "ambient_roi_jpeg_base64"
        case flashROIImageBase64 = "flash_roi_jpeg_base64"
        case features
        case captureConditions = "capture_conditions"
    }
}

/// Wire contract returned by the FastAPI gateway.
/// Treated as untrusted input and strictly decoded (NFR-07).
struct GatewayAnalyzeResponseDTO: Decodable {
    let status: String
    let predictedClass: String?
    let rationale: String?
    let observedCues: [String]?
    let refusalReason: String?
    let model: String?
    let disclaimer: String?

    enum CodingKeys: String, CodingKey {
        case status
        case predictedClass = "predicted_class"
        case rationale
        case observedCues = "observed_cues"
        case refusalReason = "refusal_reason"
        case model
        case disclaimer
    }
}

public protocol ExternalAIAnalyzing: Sendable {
    func analyze(
        scan: ScanRecord,
        settings: GatewaySettings,
        authToken: String?,
        userConsented: Bool
    ) async -> ExternalAIResult
}

public struct ExternalAIClient: ExternalAIAnalyzing {
    private let transport: HTTPTransport

    public init(transport: HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    /// Sends ONLY the cropped central ROI images and feature summary to the configured gateway,
    /// strictly requiring explicit user consent for this scan (FR-11, NFR-03, AT-05).
    public func analyze(
        scan: ScanRecord,
        settings: GatewaySettings,
        authToken: String?,
        userConsented: Bool
    ) async -> ExternalAIResult {
        // Hard consent gate before any URL construction or network I/O (AT-05).
        guard userConsented else {
            return .failure(
                code: .consentRequired,
                message: "外部AI送信の明示的同意が確認されていないため送信を中止しました。"
            )
        }

        let endpointURL: URL
        switch settings.resolvedAnalyzeURL() {
        case .success(let url):
            endpointURL = url
        case .failure(let errorCode):
            let message: String
            switch errorCode {
            case .notConfigured:
                message = "外部AIゲートウェイのURLが設定されていません。"
            case .insecureTransport:
                message = "外部AI通信にはHTTPSが必要です（localhost開発時を除く）。"
            default:
                message = "外部AIゲートウェイのURL形式が不正です。"
            }
            return .failure(code: errorCode, message: message)
        }

        let payload = ExternalAIAnalyzeRequestPayload(scan: scan)
        let encoder = JSONEncoder()
        let requestBody: Data
        do {
            requestBody = try encoder.encode(payload)
        } catch {
            return .failure(code: .invalidResponse, message: "送信データのシリアライズに失敗しました。")
        }

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = settings.requestTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = authToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = requestBody

        let startNs = DispatchTime.now().uptimeNanoseconds
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let urlError as URLError {
            let elapsedMs = elapsedMilliseconds(since: startNs)
            if urlError.code == .timedOut {
                return .failure(
                    code: .timeout,
                    message: "外部AIゲートウェイへの通信がタイムアウトしました。",
                    responseDurationMs: elapsedMs
                )
            }
            return .failure(
                code: .networkError,
                message: "外部AIゲートウェイへの接続に失敗しました（ネットワーク状態を確認してください）。",
                responseDurationMs: elapsedMs
            )
        } catch {
            let elapsedMs = elapsedMilliseconds(since: startNs)
            return .failure(
                code: .networkError,
                message: "外部AIゲートウェイとの通信中にエラーが発生しました。",
                responseDurationMs: elapsedMs
            )
        }

        let elapsedMs = elapsedMilliseconds(since: startNs)

        switch response.statusCode {
        case 200:
            break
        case 401, 403:
            return .failure(
                code: .unauthorized,
                message: "外部AIゲートウェイの認証に失敗しました（認証トークンを確認してください）。",
                responseDurationMs: elapsedMs
            )
        case 413:
            return .failure(
                code: .payloadTooLarge,
                message: "送信画像サイズがゲートウェイの上限を超えています。",
                responseDurationMs: elapsedMs
            )
        case 429:
            return .failure(
                code: .rateLimited,
                message: "ゲートウェイのレート制限に達しました。時間をおいて再試行してください。",
                responseDurationMs: elapsedMs
            )
        case 504:
            return .failure(
                code: .timeout,
                message: "外部AIモデルの応答がタイムアウトしました。",
                responseDurationMs: elapsedMs
            )
        default:
            return .failure(
                code: .serverError,
                message: "外部AIゲートウェイがエラー（HTTP \(response.statusCode)）を返しました。",
                responseDurationMs: elapsedMs
            )
        }

        let dto: GatewayAnalyzeResponseDTO
        do {
            dto = try JSONDecoder().decode(GatewayAnalyzeResponseDTO.self, from: data)
        } catch {
            return .failure(
                code: .invalidResponse,
                message: "外部AIゲートウェイから不正な形式の応答を受信しました。",
                responseDurationMs: elapsedMs
            )
        }

        let disclaimer = dto.disclaimer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDisclaimer = (disclaimer?.isEmpty == false) ? disclaimer! : MetalScannerConstants.disclaimerText

        switch dto.status {
        case "refused":
            let reason = dto.refusalReason ?? dto.rationale ?? "外部AIモデルが判定を拒否しました。"
            return ExternalAIResult(
                status: .refused,
                predictedClass: .unknown,
                rationale: reason,
                observedCues: dto.observedCues ?? [],
                model: dto.model,
                responseDurationMs: elapsedMs,
                disclaimer: resolvedDisclaimer,
                errorCode: .modelRefusal,
                errorMessage: reason
            )
        case "succeeded":
            guard let rawClass = dto.predictedClass,
                  let material = MaterialClass(rawValue: rawClass) else {
                return .failure(
                    code: .invalidResponse,
                    message: "外部AI応答の材質クラスが既定の8クラスに一致しません。",
                    model: dto.model,
                    responseDurationMs: elapsedMs
                )
            }
            let rationaleText = dto.rationale?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let rationale = rationaleText, !rationale.isEmpty else {
                return .failure(
                    code: .invalidResponse,
                    message: "外部AI応答に根拠（rationale）が含まれていません。",
                    model: dto.model,
                    responseDurationMs: elapsedMs
                )
            }
            return ExternalAIResult(
                status: .succeeded,
                predictedClass: material,
                rationale: rationale,
                observedCues: dto.observedCues ?? [],
                model: dto.model,
                responseDurationMs: elapsedMs,
                disclaimer: resolvedDisclaimer,
                errorCode: nil,
                errorMessage: nil
            )
        default:
            return .failure(
                code: .invalidResponse,
                message: "外部AI応答のステータス（\(dto.status)）が不正です。",
                model: dto.model,
                responseDurationMs: elapsedMs
            )
        }
    }

    private func elapsedMilliseconds(since startNs: UInt64) -> Double {
        let elapsedNs = DispatchTime.now().uptimeNanoseconds - startNs
        let ms = Double(elapsedNs) / 1_000_000.0
        return (ms * 100.0).rounded() / 100.0
    }
}
