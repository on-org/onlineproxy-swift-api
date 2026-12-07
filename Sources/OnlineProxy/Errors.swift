import Foundation

/// An error answer of the API: a non-2xx status with a JSON body, or a 2xx body that is only `{"error": "..."}`
/// (billing errors of `sale/order`, `sale/batchOrder`, `user/payment/check-balance`).
///
/// Branch on the ``OnlineProxyError`` case or ``status``, never on ``message``: it is localized.
public struct APIError: Sendable, Hashable {
    /// HTTP status (`200` for the billing quirk).
    public var status: Int
    /// The server's `message` (or the `error` of the billing quirk), else the HTTP reason phrase.
    public var message: String
    /// Field path (dot notation, e.g. `filters.type`) → messages; empty unless the server sent `errors`.
    public var errors: [String: [String]]
    /// The parsed response body.
    public var body: JSONValue

    public init(status: Int, message: String, errors: [String: [String]] = [:], body: JSONValue = .null) {
        self.status = status
        self.message = message
        self.errors = errors
        self.body = body
    }
}

/// Every error thrown by the SDK.
///
/// ```swift
/// do {
///     _ = try await client.orders.rotate(3122)
/// } catch OnlineProxyError.rateLimit(_, let retryAfter) {
///     print("retry in \(retryAfter ?? 60) s")
/// } catch OnlineProxyError.validation(let error) {
///     print(error.errors)
/// }
/// ```
///
/// Every API error case carries an ``APIError`` (``details``); ``status``, ``message`` and ``errors`` read it
/// for any case.
public enum OnlineProxyError: Error, Sendable, Hashable {
    /// Any other error answer: 400 business refusals, 500, and HTTP 200 `{"error": "…"}` (billing quirk).
    case api(APIError)
    /// 401 (missing or wrong token, API access disabled, IP not allowed) or 403 (another account's resource).
    case auth(APIError)
    /// 456: the account is banned.
    case banned(APIError)
    /// 404: the id in the path does not exist.
    case notFound(APIError)
    /// 422: validation failed; see ``APIError/errors``.
    case validation(APIError)
    /// 429: rate limit (60/min Client API, 120/min `v1`) or a per-proxy cooldown. `retryAfter`: seconds from the
    /// `Retry-After` header, `nil` when the server sent none (e.g. the subscription limit).
    case rateLimit(APIError, retryAfter: Int?)
    /// Network failure, request timeout, or a response that is not the expected JSON.
    ///
    /// `status` is `nil` when no response arrived; `body` holds the first 500 characters of the response body.
    case transport(message: String, status: Int?, body: String)
    /// An argument the SDK refuses before sending, e.g. a path id below 1.
    case invalidArgument(message: String)

    /// The API error of every API case; `nil` for ``transport(message:status:body:)`` and
    /// ``invalidArgument(message:)``.
    public var details: APIError? {
        switch self {
        case .api(let e), .auth(let e), .banned(let e), .notFound(let e), .validation(let e), .rateLimit(let e, _):
            return e
        case .transport, .invalidArgument:
            return nil
        }
    }

    /// HTTP status; `nil` when no response arrived or the request was not sent.
    public var status: Int? {
        if case .transport(_, let status, _) = self { return status }
        return details?.status
    }

    /// A readable description of the error.
    public var message: String {
        switch self {
        case .transport(let message, _, _), .invalidArgument(let message): return message
        default: return details?.message ?? ""
        }
    }

    /// Field path → messages of a ``validation(_:)`` error (any API error that carried `errors`); empty otherwise.
    public var errors: [String: [String]] { details?.errors ?? [:] }

    /// Seconds from `Retry-After` of a ``rateLimit(_:retryAfter:)`` error; `nil` otherwise.
    public var retryAfter: Int? {
        if case .rateLimit(_, let retryAfter) = self { return retryAfter }
        return nil
    }

    /// The error case for a non-2xx JSON answer.
    static func from(_ response: TransportResponse, body: JSONValue) -> OnlineProxyError {
        let status = response.status
        let message = body["message"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? reason(status)
        var errors: [String: [String]] = [:]
        if case .object(let fields)? = body["errors"] {
            for (key, value) in fields {
                if case .array(let list) = value { errors[key] = list.compactMap(\.stringValue) }
            }
        }
        let error = APIError(status: status, message: message, errors: errors, body: body)
        switch status {
        case 401, 403: return .auth(error)
        case 456: return .banned(error)
        case 404: return .notFound(error)
        case 422: return .validation(error)
        case 429:
            let header = response.header("Retry-After")?.trimmingCharacters(in: .whitespaces) ?? ""
            let seconds =
                !header.isEmpty && header.allSatisfy(\.isASCII) && header.allSatisfy(\.isNumber)
                ? Int(header) : nil
            return .rateLimit(error, retryAfter: seconds)
        default: return .api(error)
        }
    }

    static func reason(_ status: Int) -> String {
        let reasons = [
            400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
            422: "Unprocessable Entity", 429: "Too Many Requests", 456: "Banned", 500: "Internal Server Error",
            502: "Bad Gateway", 503: "Service Unavailable",
        ]
        return reasons[status] ?? "HTTP \(status)"
    }
}

extension OnlineProxyError: LocalizedError, CustomStringConvertible {
    public var errorDescription: String? { message }

    public var description: String {
        if let status { return "HTTP \(status): \(message)" }
        return message
    }
}

/// `30 s`, `0.5 s`.
func seconds(_ interval: TimeInterval) -> String {
    interval == interval.rounded() && abs(interval) < 1e15 ? "\(Int(interval)) s" : "\(interval) s"
}
