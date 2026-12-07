import Foundation

/// In-process fake OnlineProxy API for tests: no network, no token, no money. Time stands still unless
/// ``advanceClock(_:)`` moves it.
///
/// It is a ``Transport`` that answers like the real backend; ``client(apiKey:lang:timeout:)`` returns a normal
/// ``OnlineProxyClient`` wired to it. Control helpers change stock, balance and time, queue failures and expose
/// the state.
///
/// ```swift
/// let mock = try MockOnlineProxy(balance: "10.00")
/// let client = mock.client()
/// let tariffs = try await client.client.tariffs(ProxyFilter(geoCountry: ["DE"]))
/// let proxy = try await client.client.order(
///     filters: OrderFilter(geoCountry: ["DE"]), period: 1, price: tariffs[0].price)
/// try await client.client.rotate(proxy.rotateIpUrl ?? "")
/// ```
///
/// Thread-safe: the whole state is one value owned by this object behind one lock. Every request and every
/// helper takes the lock for its whole (short, never suspending) run, so the helpers stay synchronous — an actor
/// would make each of them `async`.
public final class MockOnlineProxy: Transport, Sendable {
    /// Base URL of clients made by ``client(apiKey:lang:timeout:)``. Never contacted.
    public static let baseURL = URL(string: "https://mock.onlineproxy.invalid/api/")!

    /// Start of the mock clock unless given: 2026-01-01T00:00:00Z.
    public static let defaultClock = Date(timeIntervalSince1970: TimeInterval(mockEpoch))

    /// What the mock sells unless `offers` is given: DE private (Vodafone, Berlin; 2.50 / 12.00 / 40.00 for
    /// 1 / 7 / 30 days) and US shared (Verizon, New York; 0.90 / 5.00 / 18.00), 5 in stock each, http and socks5.
    public static let defaultOffers: [MockOffer] = [
        MockOffer(
            country: "DE", type: .private, operator: "Vodafone", city: "Berlin", region: "Land Berlin",
            protocol: [.http, .socks5], prices: [1: "2.50", 7: "12.00", 30: "40.00"], stock: 5),
        MockOffer(
            country: "US", type: .shared, operator: "Verizon", city: "New York", region: "New York",
            protocol: [.http, .socks5], prices: [1: "0.90", 7: "5.00", 30: "18.00"], stock: 5),
    ]

    private let state: Locked<MockState>

    /// Creates a mock.
    ///
    /// - Parameters:
    ///   - apiKey: Token the mock accepts as `Authorization: Bearer <apiKey>`.
    ///   - balance: Starting balance, USD, a decimal string with at most 2 fraction digits.
    ///   - offers: What is on sale; replaces the defaults.
    ///   - clock: Start of the mock clock. Moves only with ``advanceClock(_:)``.
    ///
    /// Throws ``MockOnlineProxyError`` when `balance` is not a decimal string.
    public init(
        apiKey: String = "mock-key",
        balance: Money = "100.00",
        offers: [MockOffer] = MockOnlineProxy.defaultOffers,
        clock: Date = MockOnlineProxy.defaultClock
    ) throws {
        guard let cents = toCents(balance) else {
            throw MockOnlineProxyError(message: "MockOnlineProxy: balance must be a decimal string, got \(balance)")
        }
        state = Locked(
            MockState(
                apiKey: apiKey, balance: cents, offers: offers,
                clock: Int(clock.timeIntervalSince1970.rounded(.down))))
    }

    /// The fake transport (this object); pass it as `transport` when you build the client yourself.
    /// Any base URL works.
    public var transport: any Transport { self }

    /// A normal client wired to the mock.
    ///
    /// - Parameters:
    ///   - apiKey: `nil`: the mock's token. Pass another one to test a wrong token, `""` for none (both 401).
    ///   - lang: Language of server messages (`lang` query parameter).
    ///   - timeout: Per-request timeout, seconds.
    public func client(apiKey: String? = nil, lang: String? = nil, timeout: TimeInterval = 30) -> OnlineProxyClient {
        OnlineProxyClient(
            apiKey: apiKey ?? state.withLock { $0.apiKey }, baseURL: Self.baseURL, lang: lang, timeout: timeout,
            transport: self)
    }

    /// Sets the balance, USD (`"5.00"`). Throws ``MockOnlineProxyError`` for anything but a decimal string with
    /// at most 2 fraction digits.
    public func setBalance(_ amount: Money) throws {
        guard let cents = toCents(amount) else {
            throw MockOnlineProxyError(message: "MockOnlineProxy: amount must be a decimal string, got \(amount)")
        }
        state.withLock { $0.balance = cents }
    }

    /// The balance, USD, as `client.balance()` reports it.
    public func balance() -> Money {
        state.withLock { fromCents($0.balance) }
    }

    /// Puts an offer on sale.
    public func addOffer(_ offer: MockOffer) {
        state.withLock { $0.offers.append(offer) }
    }

    /// Sets the stock of the offer of `country` and `type`. Throws ``MockOnlineProxyError`` when there is none.
    public func setStock(_ country: String, _ type: ProxyType, _ stock: Int) throws {
        try state.withLock { state in
            guard let i = state.offers.firstIndex(where: { $0.country == country && $0.type == type }) else {
                throw MockOnlineProxyError(message: "MockOnlineProxy: no offer \(country)/\(type.rawValue)")
            }
            state.offers[i].stock = stock
        }
    }

    /// Moves the clock forward by `seconds` (≥ 0): cooldowns run down and orders expire.
    public func advanceClock(_ seconds: Int) {
        precondition(seconds >= 0, "MockOnlineProxy: advanceClock needs seconds >= 0")
        state.withLock { $0.now += seconds }
    }

    /// The order ends now: it moves to `client.proxies(expired: true)` and its operations answer 400.
    /// Throws ``MockOnlineProxyError`` for an unknown order.
    public func expire(_ orderId: Int) throws {
        try state.withLock { state in
            guard state.orders[orderId] != nil else {
                throw MockOnlineProxyError(message: "MockOnlineProxy: no order \(orderId)")
            }
            state.orders[orderId]?.stopAt = state.now
        }
    }

    /// The next request (to `path` only, relative to `/api/`, e.g. `client/v1/order`, when given) answers
    /// `status` with `body`. Default bodies: `{"message": …}` per status, `{message, errors: {}}` for 422; 429 adds
    /// `Retry-After: 60`. `failNext(200, ["error": "WARNING_LOW_BALANCE"])` reproduces the billing quirk.
    public func failNext(_ status: Int, _ body: JSONValue? = nil, path: String? = nil) {
        state.withLock { $0.failures.append(MockFailure(path: path, status: status, body: body, transport: false)) }
    }

    /// The next request (to `path` only, when given) fails at transport level: a non-JSON body with HTTP `status`.
    public func failNextTransport(status: Int = 502, path: String? = nil) {
        state.withLock { $0.failures.append(MockFailure(path: path, status: status, body: nil, transport: true)) }
    }

    /// Bought orders, oldest first (copies).
    public func orders() -> [MockOrder] {
        state.withLock { $0.orderList }
    }

    /// Every request received, in order.
    public var requests: [MockRequest] {
        state.withLock { $0.requests }
    }

    /// Back to the initializer's state: balance, offers, clock; no orders, logs or failures.
    public func reset() {
        state.withLock { $0.reset() }
    }

    /// ``Transport`` conformance: answers in-process.
    public func send(_ request: TransportRequest) async throws -> TransportResponse {
        let components = URLComponents(url: request.url, resolvingAgainstBaseURL: false)
        let path = components?.path ?? ""
        var query: [String: [String]] = [:]
        for item in components?.queryItems ?? [] { query[item.name, default: []].append(item.value ?? "") }
        let headers = Dictionary(
            request.headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, last in last })
        let req = MockRequest(
            method: request.method.uppercased(),
            path: path.range(of: "/api/").map { String(path[$0.upperBound...]) }
                ?? String(path.drop(while: { $0 == "/" })),
            query: query,
            body: request.body.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) },
            headers: headers
        )

        return state.withLock { state in
            state.requests.append(req)
            if let failure = state.takeFailure(req.path) {
                if failure.transport { return html(failure.status, "Mock transport failure") }
                return respond(
                    MockReply(
                        status: failure.status, json: failure.body ?? mockDefaultBody(failure.status),
                        headers: failure.status == 429 ? ["Retry-After": "60"] : [:]))
            }
            var known = false
            for route in mockRoutes {
                guard let id = route.match(req.path) else { continue }
                known = true
                guard route.methods.contains(req.method) else { continue }
                if !route.isPublic && headers["authorization"] != "Bearer \(state.apiKey)" {
                    return respond(.fail(401, "Unauthenticated."))
                }
                return respond(route.handler(&state, req, id))
            }
            return known
                ? respond(.fail(405, "The method is not supported for this route."))
                : html(404, "Not Found")
        }
    }
}

/// Misuse of a ``MockOnlineProxy`` helper, e.g. ``MockOnlineProxy/setStock(_:_:_:)`` for an unknown offer.
public struct MockOnlineProxyError: Error, Sendable, Hashable, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

private func respond(_ reply: MockReply) -> TransportResponse {
    if reply.status == 204 { return TransportResponse(status: 204, headers: reply.headers, body: Data()) }
    if let text = reply.text {
        return TransportResponse(status: reply.status, headers: reply.headers, body: Data(text.utf8))
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    var headers = reply.headers
    headers["Content-Type"] = "application/json"
    return TransportResponse(
        status: reply.status, headers: headers, body: (try? encoder.encode(reply.json ?? .null)) ?? Data("null".utf8))
}

private func html(_ status: Int, _ text: String) -> TransportResponse {
    TransportResponse(
        status: status, headers: ["Content-Type": "text/html"],
        body: Data("<html><body>\(status) \(text)</body></html>".utf8))
}

/// A value behind a lock: the one place the mock's state is reached from any thread.
///
/// `@unchecked Sendable`: `value` is read and written only inside `withLock`, under `lock`.
/// (`Synchronization.Mutex` needs macOS 15 / iOS 18; the package supports macOS 12 / iOS 15.)
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}
