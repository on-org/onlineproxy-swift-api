import Foundation

/// Balances and configuration (`v1/user`, `v1/config`): `client.account`.
public struct AccountAPI: Sendable {
    let requester: Requester

    /// Money and bonus balances. The money amounts are JSON numbers here (the API's exception): `Decimal`.
    public func payment() async throws -> Balances {
        try await requester.data(Balances.self, "GET", "v1/user/payment")
    }

    /// Whether the balances cover `count` proxies at `price` each, and how the payment would be split.
    ///
    /// - Parameters:
    ///   - price: Price of one proxy, e.g. `"2.50"`.
    ///   - count: 1–10.
    public func checkBalance(price: Money, count: Int) async throws -> BalanceCheck {
        try await requester.data(
            BalanceCheck.self, "GET", "v1/user/payment/check-balance",
            query: [("price", price), ("count", String(count))])
    }

    /// Rental periods, days (deprecated by the server; prefer ``SaleAPI/pools(_:period:cityRotation:)``).
    public func periods() async throws -> [Int] {
        try await requester.data([Int].self, "GET", "v1/config/periods")
    }

    /// Service fee included in catalog prices.
    public func fee() async throws -> Fee {
        try await requester.data(Fee.self, "GET", "v1/config/fee")
    }
}

/// Money balance record. Amounts are JSON numbers here (the API's exception), kept as `Decimal`.
public struct Payment: Sendable, Hashable, Codable {
    public var id: Int
    public var idUser: Int
    public var spent: Decimal
    public var incomeUsd: Decimal
    public var incomeNow: Decimal
    public var createdAt: String?
    public var updatedAt: String?
    public var balance: Decimal
}

/// Bonus balance record.
public struct Bonus: Sendable, Hashable, Codable {
    public var id: Int
    public var userId: Int
    public var balance: Money
    public var createdAt: String?
    public var updatedAt: String?
}

/// `account.payment()`.
public struct Balances: Sendable, Hashable, Codable {
    /// `nil` if the user has no balance record.
    public var payment: Payment?
    /// `nil` until the first bonus.
    public var bonus: Bonus?
}

/// `account.checkBalance(price:count:)`.
public struct BalanceCheck: Sendable, Hashable, Codable {
    public var enough: Bool
    public var lack: Money
    public var bonusUsage: Money
    public var bonusLeft: Money
    public var bonusCredit: Money
    public var balanceUsage: Money
    public var balanceLeft: Money
}

/// `account.fee()`.
public struct Fee: Sendable, Hashable, Codable {
    /// Percent of the buyer price (a JSON number).
    public var percent: Decimal
    /// Minimum fee and minimum price of one proxy.
    public var min: Money
}
