#if canImport(FoundationNetworking)
    // corelibs-foundation of Swift 5.9 does not mark `URL` as `Sendable` yet.
    @preconcurrency import Foundation
#else
    import Foundation
#endif

/// OnlineProxy API client.
///
/// ```swift
/// let client = OnlineProxyClient(apiKey: "your-token")
/// let balance = try await client.client.balance()
/// ```
///
/// Immutable and `Sendable`: share one client between tasks.
public struct OnlineProxyClient: Sendable {
    /// `https://onlineproxy.io/api/`: the client appends `client/v1/…` or `v1/…`.
    public static let defaultBaseURL = URL(string: "https://onlineproxy.io/api/")!
    /// Package version, sent in `User-Agent: onlineproxy-swift-api/<version>`.
    public static let version = "1.0.0"

    /// Client API (`client/v1`): balance, tariffs, buying one proxy, managing proxies, rotation.
    public let client: ClientAPI
    /// Catalog and purchases (`v1/sale`, `v1/deferred-orders`).
    public let sale: SaleAPI
    /// Bought orders (`v1/orders`, `v1/proxy-recoveries`).
    public let orders: OrdersAPI
    /// Balances and configuration (`v1/user`, `v1/config`).
    public let account: AccountAPI

    /// Creates a client.
    ///
    /// - Parameters:
    ///   - apiKey: API token (`<id>|<secret>`), sent as `Authorization: Bearer <apiKey>`, never in the URL. Not
    ///     needed for `client.rotate`, `sale.catalog`, `sale.countries`. `nil` or empty: no header.
    ///   - baseURL: API root; the client appends `client/v1/…` or `v1/…`. Trailing slash optional.
    ///   - lang: Language of server messages (`lang` query parameter), e.g. `en`, `ru`. `nil`: not sent (the
    ///     account language).
    ///   - timeout: Per-request timeout, seconds.
    ///   - transport: Sends the HTTP requests. Default: ``URLSessionTransport`` on `URLSession.shared`.
    public init(
        apiKey: String? = nil,
        baseURL: URL = OnlineProxyClient.defaultBaseURL,
        lang: String? = nil,
        timeout: TimeInterval = 30,
        transport: any Transport = URLSessionTransport()
    ) {
        let base = baseURL.absoluteString.hasSuffix("/") ? baseURL : URL(string: baseURL.absoluteString + "/")!
        let requester = Requester(
            apiKey: apiKey.flatMap { $0.isEmpty ? nil : $0 },
            baseURL: base,
            lang: lang.flatMap { $0.isEmpty ? nil : $0 },
            timeout: timeout,
            transport: transport
        )
        client = ClientAPI(requester: requester)
        sale = SaleAPI(requester: requester)
        orders = OrdersAPI(requester: requester)
        account = AccountAPI(requester: requester)
    }
}

/// Query parameters in order; `nil` and empty values are omitted.
typealias Query = [(String, String?)]

/// `1`/`0`, as the API expects booleans in the query.
func flag(_ value: Bool) -> String { value ? "1" : "0" }

/// A path id: a positive integer, else ``OnlineProxyError/invalidArgument(message:)`` (never sent to the server).
func pathID(_ id: Int) throws -> Int {
    guard id >= 1 else { throw OnlineProxyError.invalidArgument(message: "Expected a positive integer id, got \(id)") }
    return id
}

/// `{"data": …}` of the `v1` API.
struct DataEnvelope<T: Decodable>: Decodable {
    let data: T
}

/// The one request function every section calls: builds the request, sends it, maps errors, decodes the answer.
struct Requester: Sendable {
    static let bodyExcerpt = 500

    let apiKey: String?
    let baseURL: URL
    let lang: String?
    let timeout: TimeInterval
    let transport: any Transport

    /// Decoder of the models: the server's snake_case keys map to the Swift camelCase properties.
    /// (A new one per call: `JSONDecoder` is not `Sendable` on every supported toolchain.)
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    /// Sends the request and decodes the answer as `T`.
    func call<T: Decodable>(
        _ type: T.Type, _ method: String, _ path: String, query: Query = [], body: JSONValue? = nil, auth: Bool = true
    ) async throws -> T {
        let (data, status) = try await json(method, path, query: query, body: body, auth: auth)
        do {
            return try Self.decoder().decode(T.self, from: data)
        } catch {
            throw OnlineProxyError.transport(
                message: "Unexpected response from \(path): \(error)", status: status, body: excerpt(data))
        }
    }

    /// ``call(_:_:_:query:body:auth:)`` for a `{"data": …}` answer: returns the unwrapped value.
    func data<T: Decodable>(
        _ type: T.Type, _ method: String, _ path: String, query: Query = [], body: JSONValue? = nil
    ) async throws -> T {
        try await call(DataEnvelope<T>.self, method, path, query: query, body: body).data
    }

    /// Sends the request; returns the JSON body (empty for 204) once it passed the error checks.
    @discardableResult
    func json(_ method: String, _ path: String, query: Query = [], body: JSONValue? = nil, auth: Bool = true)
        async throws -> (Data, Int)
    {
        let response = try await send(method, path, query: query, body: body, auth: auth)
        if response.status == 204 { return (Data(), 204) }
        let json = try parse(response)
        guard (200..<300).contains(response.status) else { throw OnlineProxyError.from(response, body: json) }
        // Billing quirk: HTTP 200 {"error": "Payment not found!"} instead of an error status.
        if case .object(let object) = json, let error = object["error"]?.stringValue,
            object.keys.allSatisfy({ $0 == "error" || $0 == "message" })
        {
            throw OnlineProxyError.api(APIError(status: response.status, message: error, body: json))
        }
        return (response.body, response.status)
    }

    /// Sends the request for a file answer (`vpn-config`): any 2xx body as it is.
    func download(_ path: String) async throws -> VpnConfig {
        let response = try await send("GET", path, query: [], body: nil, auth: true)
        guard (200..<300).contains(response.status) else {
            throw OnlineProxyError.from(response, body: try parse(response))
        }
        let disposition = response.header("Content-Disposition") ?? ""
        let contentType =
            (response.header("Content-Type") ?? "application/octet-stream")
            .split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) }
            ?? "application/octet-stream"
        return VpnConfig(contentType: contentType, filename: filename(disposition), bytes: response.body)
    }

    func send(_ method: String, _ path: String, query: Query, body: JSONValue?, auth: Bool) async throws
        -> TransportResponse
    {
        let request = try build(method, path, query: query, body: body, auth: auth)
        do {
            return try await transport.send(request)
        } catch let error as CancellationError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            throw OnlineProxyError.transport(
                message: "Request timed out after \(seconds(timeout))", status: nil, body: "")
        } catch {
            throw OnlineProxyError.transport(
                message: "Network error: \(error.localizedDescription)", status: nil, body: "")
        }
    }

    func build(_ method: String, _ path: String, query: Query, body: JSONValue?, auth: Bool) throws
        -> TransportRequest
    {
        guard let url = URL(string: path, relativeTo: baseURL)?.absoluteURL,
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else {
            throw OnlineProxyError.transport(message: "Invalid URL for \(path)", status: nil, body: "")
        }
        let items = (query + [("lang", lang)]).compactMap { name, value in
            value.flatMap { $0.isEmpty ? nil : URLQueryItem(name: name, value: $0) }
        }
        components.queryItems = items.isEmpty ? nil : items
        // URLComponents leaves `+` as is, which servers read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let full = components.url else {
            throw OnlineProxyError.transport(message: "Invalid URL for \(path)", status: nil, body: "")
        }

        var headers = [
            "Accept": "application/json", "User-Agent": "onlineproxy-swift-api/\(OnlineProxyClient.version)",
        ]
        if auth, let apiKey { headers["Authorization"] = "Bearer \(apiKey)" }
        var data: Data?
        if let body {
            headers["Content-Type"] = "application/json"
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            data = try encoder.encode(body)
        }
        return TransportRequest(method: method, url: full, headers: headers, body: data, timeout: timeout)
    }

    /// The JSON body; a body that is not JSON → ``OnlineProxyError/transport(message:status:body:)``.
    private func parse(_ response: TransportResponse) throws -> JSONValue {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: response.body) else {
            throw OnlineProxyError.transport(
                message: "HTTP \(response.status): response is not JSON", status: response.status,
                body: excerpt(response.body))
        }
        return json
    }
}

/// `filename` of a `Content-Disposition` header (`attachment; filename="config.ovpn"`), `nil` when absent.
func filename(_ disposition: String) -> String? {
    for part in disposition.split(separator: ";") {
        let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard pair.count == 2, pair[0].lowercased().hasPrefix("filename") else { continue }
        var value = pair[1]
        if value.lowercased().hasPrefix("utf-8''") { value = String(value.dropFirst(7)) }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return value.isEmpty ? nil : (value.removingPercentEncoding ?? value)
    }
    return nil
}

/// The first 500 characters of a body.
func excerpt(_ data: Data) -> String {
    String(String(decoding: data, as: UTF8.self).prefix(Requester.bodyExcerpt))
}
