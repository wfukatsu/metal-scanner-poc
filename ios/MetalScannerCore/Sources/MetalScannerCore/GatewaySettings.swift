import Foundation

public struct GatewaySettings: Codable, Equatable, Sendable {
    public var baseURLString: String
    public var allowInsecureLocalhost: Bool
    public var requestTimeoutSeconds: TimeInterval

    public init(
        baseURLString: String = "",
        allowInsecureLocalhost: Bool = true,
        requestTimeoutSeconds: TimeInterval = 30.0
    ) {
        self.baseURLString = baseURLString
        self.allowInsecureLocalhost = allowInsecureLocalhost
        self.requestTimeoutSeconds = requestTimeoutSeconds
    }

    public var isConfigured: Bool {
        !baseURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func resolvedAnalyzeURL() -> Result<URL, ExternalAIErrorCode> {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.notConfigured)
        }
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return .failure(.invalidURL)
        }

        let isLocalHost = (host == "localhost" || host == "127.0.0.1" || host == "::1")
        if scheme == "https" {
            // Allowed
        } else if scheme == "http" && allowInsecureLocalhost && isLocalHost {
            // Allowed for local development only
        } else {
            return .failure(.insecureTransport)
        }

        let cleanPath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        if cleanPath.hasSuffix("/v1/analyze") {
            components.path = cleanPath
        } else {
            components.path = cleanPath + "/v1/analyze"
        }

        guard let url = components.url else {
            return .failure(.invalidURL)
        }
        return .success(url)
    }
}

/// Abstraction for secure client auth token persistence (Keychain in iOS app, in-memory in tests).
/// Implementations MUST NOT log the token in plaintext (NFR-04).
public protocol SecretTokenStore: Sendable {
    func loadToken() -> String?
    func saveToken(_ token: String?) throws
}

public final class InMemoryTokenStore: SecretTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    public init(initialToken: String? = nil) {
        self.token = initialToken
    }

    public func loadToken() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return token
    }

    public func saveToken(_ token: String?) throws {
        lock.lock()
        defer { lock.unlock() }
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.token = (trimmed?.isEmpty == false) ? trimmed : nil
    }
}
