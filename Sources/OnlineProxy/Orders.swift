import Foundation

/// Bought orders (`v1/orders`, `v1/proxy-recoveries`): `client.orders`.
public struct OrdersAPI: Sendable {
    let requester: Requester

    /// Your orders, newest first, 15 per page. The Laravel paginator is returned whole.
    ///
    /// - Parameters:
    ///   - from: Created at or after; prefer ISO-8601 with an offset (no offset = UTC+3).
    ///   - to: Created at or before.
    ///   - page: Page number, from 1.
    public func list(from: String? = nil, to: String? = nil, page: Int? = nil) async throws -> Page<BuyerOrder> {
        try await requester.call(
            Page<BuyerOrder>.self, "GET", "v1/orders/buyer",
            query: [("from", from), ("to", to), ("page", page.map(String.init))])
    }

    /// Changes rotation intervals and auto-renewal; omitted (`nil`) fields keep their values.
    ///
    /// - Parameters:
    ///   - id: Order id.
    ///   - rotateIpFreq: Minutes, 0–60; `0` — off.
    ///   - rotateCityFreq: Hours: 0, 2, 8, 12 or 24.
    ///   - prolongPeriod: ``ProlongPeriod/days(_:)`` turns auto-renewal on for that period,
    ///     ``ProlongPeriod/off`` turns it off.
    public func update(
        _ id: Int, rotateIpFreq: Int? = nil, rotateCityFreq: Int? = nil, prolongPeriod: ProlongPeriod? = nil
    )
        async throws -> Order
    {
        var body: [String: JSONValue] = [:]
        if let rotateIpFreq { body["rotate_ip_freq"] = .int(rotateIpFreq) }
        if let rotateCityFreq { body["rotate_city_freq"] = .int(rotateCityFreq) }
        switch prolongPeriod {
        case .days(let days)?: body["prolong_period"] = .int(days)
        case .off?: body["prolong_period"] = .null
        case nil: break
        }
        return try await requester.data(Order.self, "PUT", "v1/orders/\(pathID(id))", body: .object(body))
    }

    /// Queues an IP rotation (once per 60 s per order). Returns the seconds until the next one is allowed.
    public func rotate(_ id: Int) async throws -> OrderRotation {
        try await requester.call(OrderRotation.self, "POST", "v1/orders/\(pathID(id))/rotate")
    }

    /// Current connection settings of an active order (10 requests per minute per user).
    public func credentials(_ id: Int) async throws -> Credentials {
        try await requester.data(Credentials.self, "GET", "v1/orders/\(pathID(id))/credentials")
    }

    /// The IP address seen through the proxy (can take ~10 s).
    public func externalIp(_ id: Int) async throws -> ExternalIp {
        try await requester.call(ExternalIp.self, "GET", "v1/orders/\(pathID(id))/external-ip")
    }

    /// Downloads the OpenVPN configuration: `.ovpn` (`text/plain`) or a zip, depending on the provider.
    public func vpnConfig(_ id: Int) async throws -> VpnConfig {
        try await requester.download("v1/orders/\(pathID(id))/vpn-config")
    }

    /// Switches the proxy to another protocol (at most twice per order). Apply the `to` values of
    /// ``ProtocolChange/changes``.
    public func changeProtocol(_ id: Int, _ protocol: ProxyProtocol) async throws -> ProtocolChange {
        try await requester.data(
            ProtocolChange.self, "POST", "v1/orders/\(pathID(id))/protocol-change",
            body: ["protocol": .string(`protocol`.rawValue)])
    }

    /// Queues a recovery of a non-working private proxy. Poll it with ``recovery(_:)``.
    ///
    /// - Parameters:
    ///   - id: Order id.
    ///   - replaceAllowed: Allow replacing the equipment or the proxy (changes the credentials) when a
    ///     reboot does not help.
    public func recover(_ id: Int, replaceAllowed: Bool) async throws -> ProxyRecovery {
        try await requester.data(
            ProxyRecovery.self, "POST", "v1/orders/\(pathID(id))/recover",
            body: ["replace_allowed": .bool(replaceAllowed)])
    }

    /// A recovery; poll until ``ProxyRecovery/status`` is not `nil`.
    public func recovery(_ recoveryId: Int) async throws -> ProxyRecovery {
        try await requester.data(ProxyRecovery.self, "GET", "v1/proxy-recoveries/\(pathID(recoveryId))")
    }

    /// Creates the order feedback, or updates it (`nil` fields keep their values).
    ///
    /// - Parameters:
    ///   - id: Order id.
    ///   - rating: `true` — good, `false` — bad.
    ///   - review: 4–255 characters.
    public func feedback(_ id: Int, rating: Bool? = nil, review: String? = nil) async throws -> Feedback {
        var body: [String: JSONValue] = [:]
        if let rating { body["rating"] = .bool(rating) }
        if let review { body["review"] = .string(review) }
        return try await requester.data(Feedback.self, "POST", "v1/orders/\(pathID(id))/feedback", body: .object(body))
    }
}

/// Auto-renewal of ``OrdersAPI/update(_:rotateIpFreq:rotateCityFreq:prolongPeriod:)``.
public enum ProlongPeriod: Sendable, Hashable {
    /// Renew for this many days (one of the order's periods).
    case days(Int)
    /// Turn auto-renewal off (`"prolong_period": null`).
    case off
}

/// Result of the last auto-renewal.
public enum ProlongStatus: String, Sendable, Hashable, Codable, CaseIterable {
    case success
    case lowBalance = "low_balance"
    case missing
    case outOfStock = "out_of_stock"
    case failed
}

/// IP version of an order.
public enum IPVersion: String, Sendable, Hashable, Codable, CaseIterable {
    case ipv4 = "IPv4"
    case ipv6 = "IPv6"
}

/// An order (`OrderResource`).
public struct Order: Sendable, Hashable, Codable {
    public var id: Int
    public var proxyId: Int
    public var userId: Int
    public var login: String
    public var password: String
    public var `protocol`: ProxyProtocol
    public var host: String
    public var port: Int
    public var ipVersion: IPVersion
    public var `private`: Bool
    public var geoCountry: String
    public var geoRegion: String?
    public var geoCity: String?
    public var geoOperator: String?
    /// `nil` unless the order supports configurable IP rotation.
    public var rotateIpToken: String?
    /// Minutes, 0–60; `0` — off.
    public var rotateIpFreq: Int
    public var ipRotatedAt: String?
    public var cityRotation: Bool
    /// Hours: 0 (off), 2, 8, 12, 24.
    public var rotateCityFreq: Int
    public var cityRotatedAt: String?
    public var credentialsChangedAt: String?
    public var credentialsChangeSeenAt: String?
    public var fingerprint: String?
    public var price: Money
    public var fee: Money
    public var income: Money
    public var bonus: Money?
    /// Auto-renewal period, days; `nil` — off.
    public var prolongPeriod: Int?
    public var prolongStatus: ProlongStatus?
    public var prolongOrderId: Int?
    /// Days.
    public var period: Int
    public var batchOrderId: Int?
    public var stopAt: String
    public var createdAt: String?
    public var updatedAt: String?
}

/// A bonus balance transaction of an order.
public struct BonusTransaction: Sendable, Hashable, Codable {
    public var id: Int
    public var bonusId: Int
    /// `credit` or `debit`.
    public var type: String
    /// `order`.
    public var kind: String
    public var amount: Money
    public var before: Money
    public var after: Money
    public var orderId: Int
    /// `Y-m-d H:i:s` in UTC+3, not ISO-8601.
    public var createdAt: String
}

/// Cashback of an order.
public struct Cashback: Sendable, Hashable, Codable {
    public var id: Int
    public var orderId: Int
    public var percent: Int?
    public var refund: Money
    public var writeOff: Money
    public var userId: Int?
    public var createdAt: String?
    public var updatedAt: String?
}

/// The proxy of a ``BuyerOrder``.
public struct OrderProxyRef: Sendable, Hashable, Codable {
    public var id: Int
    public var hostname: String?
}

/// An order of `orders.list()`: ``Order`` plus loaded relations. The order's fields read directly
/// (`buyerOrder.ipRotatedAt`).
@dynamicMemberLookup
public struct BuyerOrder: Sendable, Hashable, Codable {
    public var order: Order
    public var proxy: OrderProxyRef
    public var cashback: Cashback?
    public var debitBonusTransaction: BonusTransaction?
    public var creditBonusTransaction: BonusTransaction?

    enum CodingKeys: String, CodingKey {
        case proxy, cashback, debitBonusTransaction, creditBonusTransaction
    }

    public subscript<T>(dynamicMember keyPath: KeyPath<Order, T>) -> T { order[keyPath: keyPath] }

    public init(from decoder: Decoder) throws {
        order = try Order(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        proxy = try c.decode(OrderProxyRef.self, forKey: .proxy)
        cashback = try c.decodeIfPresent(Cashback.self, forKey: .cashback)
        debitBonusTransaction = try c.decodeIfPresent(BonusTransaction.self, forKey: .debitBonusTransaction)
        creditBonusTransaction = try c.decodeIfPresent(BonusTransaction.self, forKey: .creditBonusTransaction)
    }

    public func encode(to encoder: Encoder) throws {
        try order.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(proxy, forKey: .proxy)
        try c.encode(cashback, forKey: .cashback)
        try c.encode(debitBonusTransaction, forKey: .debitBonusTransaction)
        try c.encode(creditBonusTransaction, forKey: .creditBonusTransaction)
    }
}

/// Links of a ``Page``.
public struct PageLinks: Sendable, Hashable, Codable {
    public var first: String
    public var last: String
    public var prev: String?
    public var next: String?
}

/// One link of ``PageMeta/links``.
public struct PageMetaLink: Sendable, Hashable, Codable {
    public var url: String?
    public var label: String
    public var page: Int?
    public var active: Bool
}

/// Meta of a ``Page``.
public struct PageMeta: Sendable, Hashable, Codable {
    public var currentPage: Int
    /// `nil` on an empty page.
    public var from: Int?
    public var lastPage: Int
    public var links: [PageMetaLink]
    public var path: String
    public var perPage: Int
    /// `nil` on an empty page.
    public var to: Int?
    public var total: Int
}

/// Laravel paginator.
public struct Page<Item: Sendable & Hashable & Codable>: Sendable, Hashable, Codable {
    public var data: [Item]
    public var links: PageLinks
    public var meta: PageMeta
}

/// `orders.rotate(_:)`.
public struct OrderRotation: Sendable, Hashable, Codable {
    /// Seconds until the next rotation is allowed.
    public var rotateIpAvailableIn: Int
}

/// Connection settings of an order.
public struct Credentials: Sendable, Hashable, Codable {
    public var `protocol`: ProxyProtocol
    public var host: String
    public var port: Int
    public var login: String
    public var password: String
}

/// `orders.externalIp(_:)`.
public struct ExternalIp: Sendable, Hashable, Codable {
    /// IPv4 or IPv6.
    public var ip: String
}

/// A downloaded VPN configuration.
public struct VpnConfig: Sendable, Hashable {
    /// `text/plain` (`.ovpn`) or `application/zip`.
    public var contentType: String
    /// From `Content-Disposition`, e.g. `config.ovpn`; `nil` when absent.
    public var filename: String?
    public var bytes: Data
}

/// A changed attribute.
public struct Change<Value: Sendable & Hashable & Codable>: Sendable, Hashable, Codable {
    public var from: Value
    public var to: Value
}

/// Changed attributes of a ``ProtocolChange``; unchanged ones are `nil`.
public struct ProtocolChanges: Sendable, Hashable, Codable {
    public var `protocol`: Change<ProxyProtocol>?
    public var login: Change<String>?
    public var password: Change<String>?
    public var host: Change<String>?
    public var port: Change<Int>?
    public var proxyId: Change<Int>?
}

/// `orders.changeProtocol(_:_:)`.
public struct ProtocolChange: Sendable, Hashable, Codable {
    public var id: Int
    public var orderId: Int
    /// Apply the `to` values.
    public var changes: ProtocolChanges
    public var createdAt: String
    public var updatedAt: String
}

/// Credentials changed by a recovery; unchanged ones are `nil`.
public struct ReplaceChanges: Sendable, Hashable, Codable {
    public var login: Change<String>?
    public var password: Change<String>?
    public var host: Change<String>?
    public var port: Change<Int>?

    enum CodingKeys: String, CodingKey {
        case login, password, host, port
    }

    public init(from decoder: Decoder) throws {
        // `[]` (an empty PHP array) when nothing changed.
        if (try? decoder.singleValueContainer().decode([JSONValue].self)) != nil {
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        login = try c.decodeIfPresent(Change<String>.self, forKey: .login)
        password = try c.decodeIfPresent(Change<String>.self, forKey: .password)
        host = try c.decodeIfPresent(Change<String>.self, forKey: .host)
        port = try c.decodeIfPresent(Change<Int>.self, forKey: .port)
    }
}

/// Stage of a ``ProxyRecovery``.
public enum RecoveryState: String, Sendable, Hashable, Codable, CaseIterable {
    case new, precheck, reboot, postcheck, replace
}

/// Reboot result of a ``ProxyRecovery``.
public enum RecoveryReboot: String, Sendable, Hashable, Codable, CaseIterable {
    case success, throttle, fail
}

/// Replacement of a ``ProxyRecovery``.
public enum RecoveryReplace: String, Sendable, Hashable, Codable, CaseIterable {
    case equipment, proxy
    case outOfStock = "out_of_stock"
}

/// Final status of a ``ProxyRecovery``.
public enum RecoveryStatus: String, Sendable, Hashable, Codable, CaseIterable {
    case success, fail, expired
}

/// A proxy recovery.
public struct ProxyRecovery: Sendable, Hashable, Codable {
    public var id: Int
    public var orderId: Int
    public var replaceAllowed: Bool
    public var state: RecoveryState
    public var precheck: Bool?
    public var reboot: RecoveryReboot?
    public var postcheck: Bool?
    public var replace: RecoveryReplace?
    /// `nil` unless replaced; all fields `nil` when nothing changed.
    public var replaceChanges: ReplaceChanges?
    /// `nil` while in progress.
    public var status: RecoveryStatus?
    public var ticketId: Int?
    /// Seconds until the next recovery is allowed.
    public var availableIn: Int
    public var createdAt: String?
    public var updatedAt: String?
}

/// Feedback of an order.
public struct Feedback: Sendable, Hashable, Codable {
    public var id: Int
    public var orderId: Int
    public var rating: Bool?
    public var review: String?
    public var createdAt: String
    public var updatedAt: String
}
