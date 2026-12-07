/// State of the mock backend. `MockState` is a value type holding everything the fake API remembers: balance,
/// offers, orders (= proxies) with their rotation times and fingerprints, recoveries, deferred orders, batch orders,
/// subscriptions, feedback, the failure queue, the request log, the id counter and the clock. Its single owner is
/// ``MockOnlineProxy``, which keeps it behind one lock; the handlers (`MockHandlers.swift`) change it only through
/// `inout` access granted by that owner.
///
/// Deterministic: ids, logins, ports and rotation tokens come from one counter; time is a fixed epoch moved only by
/// `advanceClock`. Money is kept in integer cents.

/// What the mock sells: one offer per country and type.
public struct MockOffer: Sendable, Hashable {
    /// ISO 3166-1 alpha-2.
    public var country: String
    public var type: ProxyType
    public var `operator`: String
    public var city: String
    /// `nil`: the city.
    public var region: String?
    public var `protocol`: [ProxyProtocol]
    /// Period (days) → price of one proxy, `"2.50"`.
    public var prices: [Int: Money]
    public var stock: Int
    /// Server rotation within the city. `nil`: `true` for private, `false` for shared.
    public var cityRotation: Bool?

    public init(
        country: String, type: ProxyType, operator: String, city: String, region: String? = nil,
        protocol: [ProxyProtocol], prices: [Int: Money], stock: Int, cityRotation: Bool? = nil
    ) {
        self.country = country
        self.type = type
        self.operator = `operator`
        self.city = city
        self.region = region
        self.protocol = `protocol`
        self.prices = prices
        self.stock = stock
        self.cityRotation = cityRotation
    }

    var regionName: String { region ?? city }
    var hasCityRotation: Bool { cityRotation ?? (type == .private) }
}

/// A bought proxy (order) as the mock stores it. Times are seconds since the Unix epoch.
public struct MockOrder: Sendable, Hashable {
    public internal(set) var id: Int
    public internal(set) var proxyId: Int
    public internal(set) var country: String
    public internal(set) var region: String
    public internal(set) var city: String
    public internal(set) var `operator`: String
    public internal(set) var type: ProxyType
    public internal(set) var `protocol`: ProxyProtocol
    /// Protocols of the offer.
    public internal(set) var protocols: [ProxyProtocol]
    public internal(set) var login: String
    public internal(set) var password: String
    public internal(set) var host: String
    public internal(set) var port: Int
    /// 64 characters.
    public internal(set) var token: String
    public internal(set) var cityRotation: Bool
    public internal(set) var rotateIpFreq: Int
    public internal(set) var rotateCityFreq: Int
    public internal(set) var fingerprint: String?
    /// Cents.
    public internal(set) var price: Int
    public internal(set) var period: Int
    /// Periods of the offer, for `prolong_period` validation.
    public internal(set) var periods: [Int]
    public internal(set) var prolongPeriod: Int?
    public internal(set) var batchOrderId: Int?
    public internal(set) var startAt: Int
    public internal(set) var stopAt: Int
    public internal(set) var updatedAt: Int
    /// Last `rotate?token=` (120 s window), `orders/{id}/rotate` (60 s), `rotate-city` (180 s).
    public internal(set) var rotatedByTokenAt: Int?
    public internal(set) var rotatedByOrderAt: Int?
    public internal(set) var rotatedCityAt: Int?
    public internal(set) var protocolChanges: Int
}

/// One request the mock received.
public struct MockRequest: Sendable, Hashable {
    /// `GET`, `POST` or `PUT`.
    public var method: String
    /// Path relative to `/api/`, e.g. `client/v1/balance`, `v1/sale/pools`.
    public var path: String
    /// Query as sent: name → every value in order (`geo_country[]` → `["US", "DE"]`, `lang` → `["en"]`).
    public var query: [String: [String]]
    /// Parsed JSON body, `nil` without one.
    public var body: JSONValue?
    /// Request headers, lowercase names.
    public var headers: [String: String]

    public init(
        method: String, path: String, query: [String: [String]] = [:], body: JSONValue? = nil,
        headers: [String: String] = [:]
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.body = body
        self.headers = headers
    }
}

/// A queued failure: the next matching request answers `status` with `body`, or a non-JSON body when `transport`.
struct MockFailure {
    var path: String?
    var status: Int
    var body: JSONValue?
    var transport: Bool
}

struct MockRecovery {
    var id: Int
    var orderId: Int
    var replaceAllowed: Bool
    var at: Int
}

struct MockFeedback {
    var id: Int
    var orderId: Int
    var rating: Bool?
    var review: String?
    var createdAt: Int
    var updatedAt: Int
}

struct MockDeferred {
    var id: Int
    var filters: JSONValue
    var period: Int
    var price: Int
    var at: Int
}

struct MockSubscription {
    var id: Int
    var email: String
    var filters: JSONValue
    var period: Int?
    var at: Int
}

let mockUserID = 1
let mockPeriods = [1, 7, 14, 30]
let mockFingerprints = ["Windows 7", "Windows", "Linux", "MacOS X", "Android", "iOS (low speed!)"]
/// 2026-01-01T00:00:00Z in seconds.
let mockEpoch = 1_767_225_600

/// `"2.50"` → 250. Only plain decimals with at most 2 fraction digits; anything else is `nil`.
func toCents(_ money: String) -> Int? {
    var text = Substring(money)
    let negative = text.first == "-"
    if negative { text = text.dropFirst() }
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard (1...2).contains(parts.count), let whole = parts.first, !whole.isEmpty, whole.allSatisfy(isDigit),
        let units = Int(whole)
    else { return nil }
    var cents = 0
    if parts.count == 2 {
        let fraction = parts[1]
        guard (1...2).contains(fraction.count), fraction.allSatisfy(isDigit) else { return nil }
        cents = Int(fraction.count == 1 ? fraction + "0" : fraction) ?? 0
    }
    let total = units * 100 + cents
    return negative ? -total : total
}

/// 250 → `"2.50"`.
func fromCents(_ cents: Int) -> Money {
    let abs = Swift.abs(cents)
    let fraction = abs % 100
    return "\(cents < 0 ? "-" : "")\(abs / 100).\(fraction < 10 ? "0" : "")\(fraction)"
}

func isDigit(_ c: Character) -> Bool { ("0"..."9").contains(c) }

/// `YYYY-MM-DDTHH:MM:SS.000000Z` at `seconds` since the Unix epoch, the form the backend sends.
func iso(_ seconds: Int) -> String {
    let (days, rest) = (seconds / 86_400, seconds % 86_400)
    // Civil date from days since 1970-01-01 (H. Hinnant's algorithm).
    let z = days + 719_468
    let era = z / 146_097
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let day = doy - (153 * mp + 2) / 5 + 1
    let month = mp < 10 ? mp + 3 : mp - 9
    let year = yoe + era * 400 + (month <= 2 ? 1 : 0)
    func pad(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
    return "\(year)-\(pad(month))-\(pad(day))T\(pad(rest / 3600)):\(pad(rest % 3600 / 60)):\(pad(rest % 60)).000000Z"
}

/// Days since 1970-01-01 of a civil date (H. Hinnant's algorithm).
private func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
    let y = month <= 2 ? year - 1 : year
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let doy = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146_097 + doe - 719_468
}

/// Seconds since the Unix epoch of `YYYY-MM-DD[(T| )HH:MM[:SS[.fff]]][Z|±HH:MM|±HHMM]`; a value without an offset
/// is UTC+3, as on the backend. `nil` when it is not such a date.
func parseTime(_ value: String) -> Int? {
    let chars = Array(value)
    var i = 0
    func number(_ count: Int) -> Int? {
        guard i + count <= chars.count, chars[i..<i + count].allSatisfy(isDigit) else { return nil }
        defer { i += count }
        return Int(String(chars[i..<i + count]))
    }
    func skip(_ c: Character) -> Bool {
        guard i < chars.count, chars[i] == c else { return false }
        i += 1
        return true
    }
    guard let year = number(4), skip("-"), let month = number(2), skip("-"), let day = number(2),
        (1...12).contains(month), (1...31).contains(day)
    else { return nil }
    var (hour, minute, second) = (0, 0, 0)
    if skip("T") || skip(" ") {
        guard let h = number(2), skip(":"), let m = number(2) else { return nil }
        (hour, minute) = (h, m)
        if skip(":") {
            guard let s = number(2) else { return nil }
            second = s
            if skip(".") {
                let start = i
                while i < chars.count, isDigit(chars[i]) { i += 1 }
                if i == start { return nil }
            }
        }
        guard hour < 24, minute < 60, second < 60 else { return nil }
    }
    var offset = 3 * 3600
    if skip("Z") || skip("z") {
        offset = 0
    } else if i < chars.count, chars[i] == "+" || chars[i] == "-" {
        let sign = chars[i] == "-" ? -1 : 1
        i += 1
        guard let h = number(2) else { return nil }
        _ = skip(":")
        guard let m = number(2) else { return nil }
        offset = sign * (h * 3600 + m * 60)
    }
    guard i == chars.count else { return nil }
    return daysFromCivil(year, month, day) * 86_400 + hour * 3600 + minute * 60 + second - offset
}

struct MockState {
    let apiKey: String
    let startBalance: Int
    let startOffers: [MockOffer]
    let startClock: Int

    /// Cents.
    var balance = 0
    var offers: [MockOffer] = []
    var orders: [Int: MockOrder] = [:]
    var recoveries: [Int: MockRecovery] = [:]
    /// Order id → feedback.
    var feedback: [Int: MockFeedback] = [:]
    var deferred: [MockDeferred] = []
    var subscriptions: [MockSubscription] = []
    /// Batch order id → created at.
    var batches: [Int: Int] = [:]
    var requests: [MockRequest] = []
    var failures: [MockFailure] = []
    /// Source of every id, login, port and token.
    var seq = 0
    /// Seconds since the Unix epoch.
    var now = 0

    init(apiKey: String, balance: Int, offers: [MockOffer], clock: Int) {
        self.apiKey = apiKey
        startBalance = balance
        startOffers = offers
        startClock = clock
        reset()
    }

    /// Back to the initializer's state.
    mutating func reset() {
        self = MockState(apiKey: apiKey, startBalance: startBalance, startOffers: startOffers, startClock: startClock)
    }

    private init(apiKey: String, startBalance: Int, startOffers: [MockOffer], startClock: Int) {
        self.apiKey = apiKey
        self.startBalance = startBalance
        self.startOffers = startOffers
        self.startClock = startClock
        balance = startBalance
        offers = startOffers
        now = startClock
    }

    /// Orders, oldest first.
    var orderList: [MockOrder] { orders.keys.sorted().compactMap { orders[$0] } }

    mutating func nextID() -> Int {
        seq += 1
        return seq
    }

    /// Removes and returns the first queued failure that applies to `path`.
    mutating func takeFailure(_ path: String) -> MockFailure? {
        guard let i = failures.firstIndex(where: { $0.path == nil || $0.path == path }) else { return nil }
        return failures.remove(at: i)
    }

    /// Whether the order is running now (started, not expired).
    func active(_ order: MockOrder) -> Bool { order.stopAt > now }

    /// Buys one proxy of offer `index` for `period` at `price` cents: stock −1, balance −price.
    mutating func buy(
        _ index: Int, period: Int, price: Int, protocol chosen: ProxyProtocol, batchOrderId: Int? = nil
    ) -> MockOrder {
        let id = nextID()
        offers[index].stock -= 1
        balance -= price
        let offer = offers[index]
        let digits = String(id)
        let order = MockOrder(
            id: id, proxyId: 10_000 + id, country: offer.country, region: offer.regionName, city: offer.city,
            operator: offer.operator, type: offer.type, protocol: chosen, protocols: offer.protocol,
            login: "user\(id)", password: "pass\(id)", host: "proxy\(id).mock.invalid", port: 10_000 + id,
            token: "t" + String(repeating: "0", count: max(0, 63 - digits.count)) + digits,
            cityRotation: offer.hasCityRotation, rotateIpFreq: 0, rotateCityFreq: 0, fingerprint: nil, price: price,
            period: period, periods: mockPeriods.filter { offer.prices[$0] != nil }, prolongPeriod: nil,
            batchOrderId: batchOrderId, startAt: now, stopAt: now + period * 86_400, updatedAt: now,
            rotatedByTokenAt: nil, rotatedByOrderAt: nil, rotatedCityAt: nil, protocolChanges: 0)
        orders[id] = order
        return order
    }
}
