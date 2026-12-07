/// Catalog and purchases (`v1/sale`, `v1/deferred-orders`): `client.sale`.
public struct SaleAPI: Sendable {
    let requester: Requester

    /// Public price overview per country (no token needed).
    public func catalog() async throws -> [CatalogItem] {
        try await requester.call([CatalogItem].self, "GET", "v1/sale/catalog", auth: false)
    }

    /// Country codes enabled for the catalog, sorted (no token needed). Not a list of countries in stock.
    public func countries() async throws -> [String] {
        try await requester.call(DataEnvelope<[String]>.self, "GET", "v1/sale/countries", auth: false).data
    }

    /// Sale pools: one item per period, country, type and price, with the stock at that price.
    ///
    /// - Parameters:
    ///   - filter: Proxy filters.
    ///   - period: Only this period (days: 1, 7, 14, 30).
    ///   - cityRotation: `true` — only offers with city rotation.
    public func pools(_ filter: ProxyFilter = ProxyFilter(), period: Int? = nil, cityRotation: Bool? = nil)
        async throws -> [Pool]
    {
        try await requester.data(
            [Pool].self, "GET", "v1/sale/pools",
            query: filter.query() + [("period", period.map(String.init)), ("city_rotation", cityRotation.map(flag))])
    }

    /// What `count` purchases of the pool (`filters.type`, `period`, `price`) would get.
    ///
    /// - Parameters:
    ///   - filters: Pool filters with a single `type`.
    ///   - period: Days: 1, 7, 14 or 30.
    ///   - price: A pool price.
    ///   - count: 1–10.
    ///
    /// Throws ``OnlineProxyError/api(_:)`` (400) when the pool has fewer than `count` proxies.
    public func offer(filters: OfferFilter, period: Int, price: Money, count: Int) async throws -> Offer {
        try await requester.call(
            Offer.self, "GET", "v1/sale/offer",
            query: filters.query + [("period", String(period)), ("price", price), ("count", String(count))])
    }

    /// Buys one proxy from the pool with this `period` and `price` (bonus balance first, then money). Showcase
    /// purchase: `proxyId` with `referrerShopId`. The name is kept for parity with the other SDKs.
    ///
    /// Throws ``OnlineProxyError/api(_:)``: 400 `Insufficient funds.` / `No proxies available to order`, or HTTP 200
    /// `{"error": …}` (billing).
    public func orderMany(
        filters: OrderFilter = OrderFilter(), period: Int, price: Money, proxyId: Int? = nil,
        referrerShopId: String? = nil
    ) async throws -> Order {
        try await requester.data(
            Order.self, "POST", "v1/sale/order",
            body: purchase(filters, period: period, price: price, proxyId: proxyId, referrerShopId: referrerShopId))
    }

    /// Queues the purchase of `count` (2–10) proxies from one pool; bought by a background job.
    public func batchOrder(filters: OrderFilter = OrderFilter(), period: Int, price: Money, count: Int)
        async throws -> BatchOrder
    {
        var body = purchaseBody(filters, ["period": .int(period), "price": .string(price)])
        body["count"] = .int(count)
        return try await requester.data(BatchOrder.self, "POST", "v1/sale/batchOrder", body: .object(body))
    }

    /// E-mail notification once matching proxies are in stock. An identical open subscription is returned as is.
    ///
    /// - Parameters:
    ///   - filters: The proxies to wait for.
    ///   - period: `nil` = any period.
    ///   - email: Where to send the notification.
    ///
    /// Throws ``OnlineProxyError/api(_:)`` 400 while matching proxies are in stock,
    /// ``OnlineProxyError/rateLimit(_:retryAfter:)`` (no `retryAfter`) at 25 open subscriptions.
    public func subscribe(filters: OrderFilter = OrderFilter(), period: Int? = nil, email: String) async throws
        -> Subscription
    {
        var body = purchaseBody(filters, ["email": .string(email)])
        if let period { body["period"] = .int(period) }
        return try await requester.data(Subscription.self, "POST", "v1/sale/order/subscriptions", body: .object(body))
    }

    /// Your deferred orders (not paginated).
    ///
    /// - Parameters:
    ///   - status: Only deferred orders in this status; `nil` = any.
    ///   - recent: `true` — only those updated within the last 30 minutes.
    public func deferredOrders(status: DeferredOrderStatus? = nil, recent: Bool? = nil) async throws
        -> [DeferredOrder]
    {
        try await requester.data(
            [DeferredOrder].self, "GET", "v1/deferred-orders",
            query: [("status", status?.rawValue), ("recent", recent.map(flag))])
    }

    /// Saves a purchase to run after a balance top-up that references it. No debit now.
    public func createDeferredOrder(
        filters: OrderFilter = OrderFilter(), period: Int, price: Money, proxyId: Int? = nil,
        referrerShopId: String? = nil
    ) async throws -> DeferredOrder {
        try await requester.data(
            DeferredOrder.self, "POST", "v1/deferred-orders",
            body: purchase(filters, period: period, price: price, proxyId: proxyId, referrerShopId: referrerShopId))
    }

    private func purchase(_ filters: OrderFilter, period: Int, price: Money, proxyId: Int?, referrerShopId: String?)
        -> JSONValue
    {
        var body = purchaseBody(filters, ["period": .int(period), "price": .string(price)])
        if let proxyId { body["proxy_id"] = .int(proxyId) }
        if let referrerShopId { body["referrer_shop_id"] = .string(referrerShopId) }
        return .object(body)
    }

    /// `fields` plus `filters` when any is set.
    private func purchaseBody(_ filters: OrderFilter, _ fields: [String: JSONValue]) -> [String: JSONValue] {
        var body = fields
        body["filters"] = filters.body
        return body
    }
}

/// Price of one proxy type in the catalog.
public struct CatalogTypePrice: Sendable, Hashable, Codable {
    public var type: ProxyType
    /// `nil` — not in stock.
    public var price: Money?
}

/// Prices of one period in the catalog.
public struct CatalogPeriod: Sendable, Hashable, Codable {
    /// 1, 7 or 30.
    public var period: Int
    public var types: [CatalogTypePrice]
}

/// One country of `sale.catalog()`.
public struct CatalogItem: Sendable, Hashable, Codable {
    public var country: String
    /// `shared`, then `private`.
    public var types: [CatalogTypePrice]
    /// Periods 1, 7, 30 in this order.
    public var periods: [CatalogPeriod]
}

/// Country and type of a ``Pool``.
public struct PoolFilters: Sendable, Hashable, Codable {
    public var geoCountry: String
    public var type: ProxyType
}

/// A sale pool.
public struct Pool: Sendable, Hashable, Codable {
    public var filters: PoolFilters
    /// Proxies available at this price.
    public var count: Int
    /// Pass it unchanged to ``SaleAPI/orderMany(filters:period:price:proxyId:referrerShopId:)`` /
    /// ``SaleAPI/batchOrder(filters:period:price:count:)``.
    public var price: Money
    /// Days.
    public var period: Int
}

/// IP rotation of an ``Offer``.
public struct OfferRotation: Sendable, Hashable, Codable {
    public var configurable: Bool
    public var freq: [Int]?
}

/// `sale.offer(…)`: what the purchases would get.
public struct Offer: Sendable, Hashable, Codable {
    public var geoCity: [String]
    public var geoOperator: [String]
    /// `nil` when unknown.
    public var rotate: OfferRotation?
    /// `3g`, `4g`, `5g`.
    public var network: [String]
    public var vpn: Bool
    public var fingerprintSupported: Bool
}

/// Filters as the server stores them: every key present, empty list = any.
public struct SaleFilters: Sendable, Hashable, Codable {
    public var geoCountry: [String]
    public var geoRegion: [String]
    public var geoCity: [String]
    public var geoOperator: [String]
    public var type: [ProxyType]
    public var `protocol`: [ProxyProtocol]
    public var cityRotation: Bool
}

/// Status of a ``BatchOrder``.
public enum BatchOrderStatus: String, Sendable, Hashable, Codable, CaseIterable {
    case new
    case inProgress = "in_progress"
    case success
    case lowBalance = "low_balance"
    case outOfStock = "out_of_stock"
    case failed, expired, timeout
}

/// `sale.batchOrder(…)`.
public struct BatchOrder: Sendable, Hashable, Codable {
    public var id: Int
    public var userId: Int
    public var filters: SaleFilters
    public var period: Int
    public var price: Money
    public var count: Int
    /// Always ``BatchOrderStatus/new`` in the create response.
    public var status: BatchOrderStatus
    public var createdAt: String
    public var updatedAt: String
}

/// `sale.subscribe(…)`.
public struct Subscription: Sendable, Hashable, Codable {
    public var id: Int
    public var userId: Int
    public var email: String
    public var filters: SaleFilters
    /// `nil` — any period.
    public var period: Int?
    public var checkAt: String?
    public var satisfiedAt: String?
    public var createdAt: String
    public var updatedAt: String
}

/// Status of a ``DeferredOrder``.
public enum DeferredOrderStatus: String, Sendable, Hashable, Codable, CaseIterable {
    case new, pending, success, missing
    case lowBalance = "low_balance"
    case failed, expired
}

/// A deferred order.
public struct DeferredOrder: Sendable, Hashable, Codable {
    public var id: Int
    public var userId: Int
    public var paymentOrderId: Int?
    public var shopUserId: Int?
    public var proxyId: Int?
    public var filters: SaleFilters
    public var period: Int
    public var price: Money
    public var testAllowReal: Bool
    public var status: DeferredOrderStatus
    public var orderId: Int?
    public var createdAt: String
    public var updatedAt: String
}
