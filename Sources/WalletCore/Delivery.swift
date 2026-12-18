import Foundation

struct Destination: Codable, Equatable {
    let url: URL
    let source: SourceKind
    let scope: Scope

    static func validate(_ input: String) -> URL? {
        guard !input.contains("\\"), let parts = URLComponents(string: input, encodingInvalidCharacters: false),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.query == nil, !(parts.percentEncodedHost?.contains("%") ?? true),
              (1...65535).contains(parts.port ?? 443) else { return nil }
        return parts.url
    }

    var projection: Projection { Projection(scope: scope, namespace: source.rawValue + "|" + url.absoluteString) }
}

enum Failure: String, Codable, Error {
    case credentials, rejected, network, throttled, server, storage, access, tls
    var transient: Bool { self == .network || self == .throttled || self == .server }

    var message: String {
        switch self {
        case .credentials: "Sign in failed. Replace the destination token and retry."
        case .rejected: "The endpoint rejected this batch. Check its route and schema, then retry."
        case .network: "Network unavailable. Check your connection and retry."
        case .throttled: "The endpoint is rate limiting sends."
        case .server: "The destination is temporarily unavailable."
        case .storage: "Local storage is unavailable. Unlock your phone and check free space."
        case .access: "Wallet access changed. Review Settings and approve a new connection."
        case .tls: "A secure connection failed. Check the server certificate before retrying."
        }
    }
}

struct Response {
    let status: Int
    var retryAfter: String? = nil
    var failure: Failure? {
        switch status {
        case 200..<300: nil
        case 401, 403: .credentials
        case 408: .network
        case 429: .throttled
        case 500..<600: .server
        default: .rejected
        }
    }

    static func retryDate(_ header: String?, now: Date, attempt: Int, jitter: Double = .random(in: 0.5...1)) -> Date {
        let backoff = now.addingTimeInterval(min(3600, 15 * pow(2, Double(min(8, attempt)))) * jitter)
        guard let header else { return backoff }
        if let seconds = Int(header), seconds >= 0 { return max(backoff, now.addingTimeInterval(Double(seconds))) }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = .gmt
        parser.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        return max(backoff, parser.date(from: header) ?? now)
    }
}

protocol Transport {
    func post(url: URL, token: String, batch: Batch) async throws -> Response
}

final class HTTPS: NSObject, URLSessionTaskDelegate, Transport {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func post(url: URL, token: String, batch: Batch) async throws -> Response {
        guard Destination.validate(url.absoluteString) == url else { throw Failure.rejected }
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.credentials }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(batch.batch_id, forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = try batch.encoded()
        do {
            try Task.checkCancellation()
            let (_, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == url else { throw Failure.rejected }
            return Response(status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        } catch let error as URLError {
            switch error.code {
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .secureConnectionFailed,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected:
                throw Failure.tls
            default: throw Failure.network
            }
        }
    }
}
