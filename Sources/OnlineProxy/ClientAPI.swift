import Foundation

/// Client API (`client/v1`): `client.client`. Balance, tariffs, buying one proxy, managing proxies, rotation.
public struct ClientAPI: Sendable {
    let requester: Requester

    /// Account balance in USD.
    public func balance() async throws -> Balance {
        try await requester.call(Balance.self, "GET", "client/v1/balance")
    }

    /// Filter values of proxies available for purchase under `filter`. Lists are normalized to arrays (the server
    /// may send objects with numeric keys).
    public func filters(_ filter: ProxyFilter = ProxyFilter()) async throws -> AvailableFilters {
        try await requester.call(AvailableFilters.self, "GET", "client/v1/filters", query: filter.query())
    }

    /// Periods available under `filter` with their current minimum price. Empty when nothing is available.
    public func tariffs(_ filter: ProxyFilter = ProxyFilter()) async throws -> [Tariff] {
        try await requester.call([Tariff].self, "GET", "client/v1/tariffs", query: filter.query())
    }

    /// Buys one proxy and charges the balance. Not idempotent.
    ///
    /// - Parameters:
    ///   - filters: What to buy; empty = any proxy.
    ///   - period: Rental period, days.
    ///   - price: Must equal the current ``Tariff/price`` of ``tariffs(_:)`` for `period` and the same filters.
    ///
    /// Throws ``OnlineProxyError/api(_:)`` (400) when nothing matches, the price differs, or the balance is low;
    /// ``OnlineProxyError/validation(_:)`` for a missing or invalid `period`/`price`.
    public func order(filters: OrderFilter = OrderFilter(), period: Int, price: Money) async throws -> Proxy {
        var body: [String: JSONValue] = ["period": .int(period), "price": .string(price)]
        body["filters"] = filters.body
        return try await requester.call(Proxy.self, "POST", "client/v1/order", body: .object(body))
    }

    /// Your active proxies, or with `expired: true` the finished ones. No pagination, no guaranteed order.
    public func proxies(expired: Bool? = nil) async throws -> [Proxy] {
        try await requester.call([Proxy].self, "GET", "client/v1/proxies", query: [("expired", expired.map(flag))])
    }

    /// One proxy, in any state. Throws ``OnlineProxyError/notFound(_:)`` for an unknown id.
    public func proxy(_ id: Int) async throws -> Proxy {
        try await requester.call(Proxy.self, "GET", "client/v1/proxies/\(pathID(id))")
    }

    /// Changes the automatic IP / city rotation frequency; `0` disables it. `nil` keeps the value.
    ///
    /// - Parameters:
    ///   - id: Proxy id.
    ///   - rotateIpFreq: Minutes, 0–60.
    ///   - rotateCityFreq: Hours: 0, 2, 8, 12 or 24.
    ///
    /// Returns the updated proxy. Throws ``OnlineProxyError/validation(_:)`` for an out-of-range value.
    public func updateProxy(_ id: Int, rotateIpFreq: Int? = nil, rotateCityFreq: Int? = nil) async throws -> Proxy {
        var body: [String: JSONValue] = [:]
        if let rotateIpFreq { body["rotate_ip_freq"] = .int(rotateIpFreq) }
        if let rotateCityFreq { body["rotate_city_freq"] = .int(rotateCityFreq) }
        return try await requester.call(Proxy.self, "PUT", "client/v1/proxies/\(pathID(id))", body: .object(body))
    }

    /// Queues a change of the proxy server within the city (once per 180 s per proxy; 202 = queued).
    /// Throws ``OnlineProxyError/rateLimit(_:retryAfter:)`` within the cooldown.
    public func rotateCity(_ id: Int) async throws {
        try await requester.json("POST", "client/v1/proxies/\(pathID(id))/rotate-city")
    }

    /// TCP-fingerprint profiles of a private proxy and the current one.
    public func fingerprintProfiles(_ id: Int) async throws -> FingerprintProfiles {
        try await requester.call(
            FingerprintProfiles.self, "GET", "client/v1/proxies/\(pathID(id))/fingerprint-profiles")
    }

    /// Sets the TCP-fingerprint profile (one of ``FingerprintProfiles/profiles``), or resets it with `nil`.
    public func setFingerprint(_ id: Int, _ value: String?) async throws {
        try await requester.json(
            "PUT", "client/v1/proxies/\(pathID(id))/fingerprint",
            body: ["fingerprint": value.map(JSONValue.string) ?? .null])
    }

    /// Queues an IP rotation by the proxy's rotation token, once per 120 s per proxy (202 = queued). Sends no
    /// bearer token.
    ///
    /// - Parameter tokenOrURL: The `token` of ``Proxy/rotateIpUrl``, or the whole URL.
    public func rotate(_ tokenOrURL: String) async throws {
        var token = tokenOrURL
        let lower = tokenOrURL.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            token = URLComponents(string: tokenOrURL)?.queryItems?.first { $0.name == "token" }?.value ?? ""
        }
        try await requester.json("GET", "client/v1/rotate", query: [("token", token)], auth: false)
    }
}

/// `client.balance()`.
public struct Balance: Sendable, Hashable, Codable {
    /// Balance in USD; negative when below zero.
    public var balance: Money
}

/// A city of ``AvailableFilters``.
public struct FilterCity: Sendable, Hashable, Codable {
    public var geoCity: String
    public var geoCountry: String
}

/// An operator of ``AvailableFilters``.
public struct FilterOperator: Sendable, Hashable, Codable {
    public var geoOperator: String
    public var geoCountry: String
}

/// `client.filters()`: lists normalized to arrays (the server may send objects with numeric keys).
public struct AvailableFilters: Sendable, Hashable, Codable {
    /// May contain `nil` (a device without a country).
    public var geoCountry: [String?]
    /// May contain `nil` (a device without a region).
    public var geoRegion: [String?]
    public var geoCity: [FilterCity]
    public var geoOperator: [FilterOperator]
    public var type: [ProxyType]
    public var `protocol`: [ProxyProtocol]

    enum CodingKeys: String, CodingKey {
        case geoCountry, geoRegion, geoCity, geoOperator, type, `protocol`
    }

    public init(
        geoCountry: [String?], geoRegion: [String?], geoCity: [FilterCity], geoOperator: [FilterOperator],
        type: [ProxyType], protocol: [ProxyProtocol]
    ) {
        self.geoCountry = geoCountry
        self.geoRegion = geoRegion
        self.geoCity = geoCity
        self.geoOperator = geoOperator
        self.type = type
        self.protocol = `protocol`
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func list<T: Decodable>(_ key: CodingKeys) throws -> [T] {
            try c.decodeIfPresent(ListOrObject<T>.self, forKey: key)?.values ?? []
        }
        geoCountry = try list(.geoCountry)
        geoRegion = try list(.geoRegion)
        geoCity = try list(.geoCity)
        geoOperator = try list(.geoOperator)
        type = try list(.type)
        `protocol` = try list(.protocol)
    }
}

/// A rental period with its current minimum price.
public struct Tariff: Sendable, Hashable, Codable {
    /// Days.
    public var period: Int
    /// Minimum price for the period: pass it unchanged to ``ClientAPI/order(filters:period:price:)``.
    public var price: Money
}

/// A purchased proxy (Client API `ProxyResource`).
public struct Proxy: Sendable, Hashable, Codable {
    public var id: Int
    public var login: String?
    public var password: String?
    public var `protocol`: ProxyProtocol
    public var host: String
    public var port: Int
    public var geoCountry: String
    public var geoCity: String?
    public var geoOperator: String?
    public var `private`: Bool
    /// `/rotate` URL with the proxy token; `nil` when IP rotation on demand is not supported. Keep it secret.
    public var rotateIpUrl: String?
    /// Automatic IP rotation, minutes (0–60); `0` — off.
    public var rotateIpFreq: Int
    /// Fixed intervals enforced by the provider; `nil` when configurable via `rotateIpFreq` or unsupported.
    public var rotateIpFreqOptions: [Int]?
    public var cityRotation: Bool
    /// City rotation, hours: 0 (off), 2, 8, 12, 24.
    public var rotateCityFreq: Int
    /// ISO-8601 UTC.
    public var startAt: String
    /// ISO-8601 UTC.
    public var stopAt: String
}

/// `client.fingerprintProfiles(_:)`.
public struct FingerprintProfiles: Sendable, Hashable, Codable {
    /// Values accepted by ``ClientAPI/setFingerprint(_:_:)``.
    public var profiles: [String]
    /// `nil` — the provider default.
    public var current: String?
}
