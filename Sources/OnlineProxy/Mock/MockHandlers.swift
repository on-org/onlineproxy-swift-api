/// The mock's routes: method + path (relative to `/api/`) → handler. A handler gets the state, the request and the
/// path id and returns the HTTP answer the real backend would send. Shapes follow `openapi/*.yml` and the live
/// captures; behaviour follows `CONVENTIONS.md` "Backend facts". Auth, queued failures and unknown routes are the
/// transport's job (`MockOnlineProxy.swift`), not the handlers'.

/// An answer of a handler.
struct MockReply {
    var status: Int
    /// JSON body; `nil` for 204 or a text answer.
    var json: JSONValue?
    /// Non-JSON body (vpn-config).
    var text: String?
    var headers: [String: String] = [:]

    static func ok(_ json: JSONValue, _ status: Int = 200) -> MockReply { MockReply(status: status, json: json) }

    static func fail(_ status: Int, _ message: String, headers: [String: String] = [:]) -> MockReply {
        MockReply(status: status, json: ["message": .string(message)], headers: headers)
    }

    static func notFound(_ model: String = "Order") -> MockReply { fail(404, "\(model) not found.") }

    /// 422 in Laravel's shape: `message` is the first error plus "(and N more errors)".
    static func invalid(_ errors: ValidationErrors) -> MockReply {
        let all = errors.keys.flatMap { errors.map[$0] ?? [] }
        let more = all.count - 1
        let message =
            more > 0
            ? "\(all[0]) (and \(more) more error\(more > 1 ? "s" : ""))" : all.first ?? "The given data was invalid."
        let object = errors.map.mapValues { JSONValue.array($0.map(JSONValue.string)) }
        return MockReply(status: 422, json: ["message": .string(message), "errors": .object(object)])
    }

    static func invalid(_ key: String, _ message: String) -> MockReply {
        var errors = ValidationErrors()
        errors[key] = [message]
        return invalid(errors)
    }
}

/// Field → messages, in insertion order (the order of Laravel's rules).
struct ValidationErrors {
    private(set) var keys: [String] = []
    private(set) var map: [String: [String]] = [:]

    var isEmpty: Bool { keys.isEmpty }

    subscript(key: String) -> [String]? {
        get { map[key] }
        set {
            if map[key] == nil, newValue != nil { keys.append(key) }
            if newValue == nil { keys.removeAll { $0 == key } }
            map[key] = newValue
        }
    }
}

/// Wire filters, as in request bodies (`geo_country`, …, `city_rotation`).
struct WireFilter: Equatable {
    var lists: [String: [String]] = [:]
    var cityRotation: Bool?

    func list(_ key: String) -> [String] { lists[key] ?? [] }

    /// Filters as the server stores them: every key present, empty list = any.
    var stored: JSONValue {
        var object: [String: JSONValue] = [:]
        for key in listKeys { object[key] = .array(list(key).map(JSONValue.string)) }
        object["city_rotation"] = .bool(cityRotation ?? false)
        return .object(object)
    }
}

private let listKeys = ["geo_country", "geo_region", "geo_city", "geo_operator", "type", "protocol"]
private let cityFreqs = [0, 2, 8, 12, 24]
private let minPriceCents = 30
private let feePercent = 30
private let perPage = 15
private let maxSubscriptions = 25
private let site = "https://onlineproxy.io/api/"
private let boolTrue = ["1", "true", "on", "yes"]
private let boolAny = boolTrue + ["0", "false", "off", "no"]

/// 429 for a per-proxy cooldown: remaining seconds in the message and `Retry-After`.
private func cooldown(_ state: MockState, _ last: Int?, _ window: Int) -> MockReply? {
    guard let last, state.now - last < window else { return nil }
    let left = window - (state.now - last)
    return .fail(429, "Too many attempts. Try again in \(left) seconds.", headers: ["Retry-After": String(left)])
}

// MARK: - request reading

extension MockRequest {
    /// The JSON body as an object; empty when it is none.
    var object: [String: JSONValue] {
        if case .object(let object)? = body { return object }
        return [:]
    }

    /// The first value of `key` in the query.
    func one(_ key: String) -> String? { query[key]?.first }

    /// Values of `key[]` in the query.
    func list(_ key: String) -> [String] { query["\(key)[]"] ?? [] }
}

private func queryFilter(_ req: MockRequest, prefix: String? = nil) -> WireFilter {
    var filter = WireFilter()
    for key in listKeys {
        let values = req.list(prefix.map { "\($0)[\(key)]" } ?? key)
        if !values.isEmpty { filter.lists[key] = values }
    }
    return filter
}

/// `filters` of a JSON body: 422 errors when a list is not a list of strings.
private func bodyFilter(_ body: [String: JSONValue], _ errors: inout ValidationErrors) -> WireFilter {
    var filter = WireFilter()
    guard let raw = body["filters"], raw != .null else { return filter }
    guard case .object(let object) = raw else {
        errors["filters"] = ["The filters field must be an array."]
        return filter
    }
    for key in listKeys {
        guard let value = object[key], value != .null else { continue }
        if case .array(let items) = value, items.allSatisfy({ $0.stringValue != nil }) {
            if !items.isEmpty { filter.lists[key] = items.compactMap(\.stringValue) }
        } else {
            errors["filters.\(key)"] = ["The filters.\(key) field must be an array."]
        }
    }
    if let value = object["city_rotation"] {
        switch value {
        case .bool(let b): filter.cityRotation = b
        case .int(let i) where i == 0 || i == 1: filter.cityRotation = i == 1
        case .string(let s) where boolAny.contains(s): filter.cityRotation = boolTrue.contains(s)
        default: errors["filters.city_rotation"] = ["The filters.city_rotation field must be true or false."]
        }
    }
    return filter
}

/// Laravel's `integer` + `in` rule on a body or query value.
private func intIn(_ value: JSONValue?, _ allowed: [Int]) -> Int? {
    let n: Int?
    switch value {
    case .int(let i)?: n = i
    case .string(let s)?:
        let digits = s.hasPrefix("-") ? s.dropFirst() : Substring(s)
        n = !digits.isEmpty && digits.allSatisfy(isDigit) ? Int(s) : nil
    default: n = nil
    }
    return n.flatMap { allowed.contains($0) ? $0 : nil }
}

private func isBlank(_ value: JSONValue?) -> Bool {
    value == nil || value == .null || value == .string("")
}

/// A money string from the body (a JSON number is rejected) or the query: positive, ≤ 999999.99; cents.
private func price(_ value: JSONValue?, _ errors: inout ValidationErrors) -> Int {
    if isBlank(value) {
        errors["price"] = ["The price field is required."]
        return 0
    }
    guard let text = value?.stringValue, !text.hasPrefix("-"), let cents = toCents(text), cents > 0,
        cents <= 99_999_999
    else {
        errors["price"] = ["The price field format is invalid."]
        return 0
    }
    return cents
}

private func period(_ value: JSONValue?, _ errors: inout ValidationErrors, required: Bool = true) -> Int? {
    if isBlank(value) {
        if required { errors["period"] = ["The period field is required."] }
        return nil
    }
    let p = intIn(value, mockPeriods)
    if p == nil { errors["period"] = ["The selected period is invalid."] }
    return p
}

private func query(_ value: String?) -> JSONValue? { value.map(JSONValue.string) }

// MARK: - catalog

private func matches(_ offer: MockOffer, _ f: WireFilter) -> Bool {
    func has(_ key: String, _ value: String) -> Bool { f.list(key).isEmpty || f.list(key).contains(value) }
    let protocols = f.list("protocol")
    return has("geo_country", offer.country) && has("geo_region", offer.regionName) && has("geo_city", offer.city)
        && has("geo_operator", offer.operator) && has("type", offer.type.rawValue)
        && (protocols.isEmpty || offer.protocol.contains { protocols.contains($0.rawValue) })
        && (f.cityRotation != true || offer.hasCityRotation)
}

/// Indexes of the offers in stock that match `f`.
private func inStock(_ state: MockState, _ f: WireFilter) -> [Int] {
    state.offers.indices.filter { state.offers[$0].stock > 0 && matches(state.offers[$0], f) }
}

private func offerPrice(_ offer: MockOffer, _ period: Int) -> Int? { offer.prices[period].flatMap(toCents) }

/// Minimum price of `period` among `offers`, cents; `nil` when none sells it.
private func minPrice(_ offers: [MockOffer], _ period: Int) -> Int? {
    offers.compactMap { offerPrice($0, period) }.min()
}

private func unique<T>(_ values: [T], key: (T) -> String) -> [T] {
    var seen = Set<String>()
    return values.filter { seen.insert(key($0)).inserted }
}

private func unique(_ values: [String]) -> [String] { unique(values) { $0 } }

/// The protocol a purchase gets: the first one of the offer the filter allows.
private func pickProtocol(_ offer: MockOffer, _ f: WireFilter) -> ProxyProtocol {
    let allowed = f.list("protocol")
    return offer.protocol.first { allowed.isEmpty || allowed.contains($0.rawValue) } ?? offer.protocol.first ?? .http
}

// MARK: - views

private func optional(_ value: Int?) -> JSONValue { value.map(JSONValue.int) ?? .null }
private func optional(_ value: String?) -> JSONValue { value.map(JSONValue.string) ?? .null }
private func time(_ value: Int?) -> JSONValue { value.map { .string(iso($0)) } ?? .null }

private func proxyView(_ o: MockOrder) -> JSONValue {
    [
        "id": .int(o.id),
        "login": .string(o.login),
        "password": .string(o.password),
        "protocol": .string(o.protocol.rawValue),
        "host": .string(o.host),
        "port": .int(o.port),
        "geo_country": .string(o.country),
        "geo_city": .string(o.city),
        "geo_operator": .string(o.operator),
        "private": .bool(o.type == .private),
        "rotate_ip_url": .string("\(site)client/v1/rotate?token=\(o.token)"),
        "rotate_ip_freq": .int(o.rotateIpFreq),
        "rotate_ip_freq_options": .null,
        "city_rotation": .bool(o.cityRotation),
        "rotate_city_freq": .int(o.rotateCityFreq),
        "start_at": .string(iso(o.startAt)),
        "stop_at": .string(iso(o.stopAt)),
    ]
}

private func orderFields(_ o: MockOrder) -> [String: JSONValue] {
    let fee = max(minPriceCents, Int((Double(o.price * feePercent) / 100).rounded()))
    let rotatedAt = [o.rotatedByTokenAt, o.rotatedByOrderAt].compactMap { $0 }.max()
    return [
        "id": .int(o.id),
        "proxy_id": .int(o.proxyId),
        "user_id": .int(mockUserID),
        "login": .string(o.login),
        "password": .string(o.password),
        "protocol": .string(o.protocol.rawValue),
        "host": .string(o.host),
        "port": .int(o.port),
        "ip_version": "IPv4",
        "private": .bool(o.type == .private),
        "geo_country": .string(o.country),
        "geo_region": .string(o.region),
        "geo_city": .string(o.city),
        "geo_operator": .string(o.operator),
        "rotate_ip_token": .string(o.token),
        "rotate_ip_freq": .int(o.rotateIpFreq),
        "ip_rotated_at": time(rotatedAt),
        "city_rotation": .bool(o.cityRotation),
        "rotate_city_freq": .int(o.rotateCityFreq),
        "city_rotated_at": time(o.rotatedCityAt),
        "credentials_changed_at": .null,
        "credentials_change_seen_at": .null,
        "fingerprint": optional(o.fingerprint),
        "price": .string(fromCents(o.price)),
        "fee": .string(fromCents(fee)),
        "income": .string(fromCents(o.price - fee)),
        "bonus": .null,
        "prolong_period": optional(o.prolongPeriod),
        "prolong_status": .null,
        "prolong_order_id": .null,
        "period": .int(o.period),
        "batch_order_id": optional(o.batchOrderId),
        "stop_at": .string(iso(o.stopAt)),
        "created_at": .string(iso(o.startAt)),
        "updated_at": .string(iso(o.updatedAt)),
    ]
}

private func orderView(_ o: MockOrder) -> JSONValue { .object(orderFields(o)) }

private func buyerOrderView(_ o: MockOrder) -> JSONValue {
    var fields = orderFields(o)
    fields["proxy"] = ["id": .int(o.proxyId), "hostname": .null]
    fields["cashback"] = .null
    fields["debit_bonus_transaction"] = .null
    fields["credit_bonus_transaction"] = .null
    return .object(fields)
}

// MARK: - client API

private func balance(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    .ok(["balance": .string(fromCents(state.balance))])
}

private func filters(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    let offers = inStock(state, queryFilter(req)).map { state.offers[$0] }
    let countries = unique(offers.map(\.country))
    // The backend de-duplicates with array_unique and keeps the keys: reproduce the object form for > 2 countries.
    let geoCountry: JSONValue =
        countries.count > 2
        ? .object(Dictionary(uniqueKeysWithValues: countries.enumerated().map { (String($0 * 2), .string($1)) }))
        : .array(countries.map(JSONValue.string))
    let cities = unique(offers.map { ($0.city, $0.country) }) { "\($0.0)|\($0.1)" }
    let operators = unique(offers.map { ($0.operator, $0.country) }) { "\($0.0)|\($0.1)" }
    return .ok([
        "geo_country": geoCountry,
        "geo_region": .array(unique(offers.map(\.regionName)).map(JSONValue.string)),
        "geo_city": .array(cities.map { ["geo_city": .string($0.0), "geo_country": .string($0.1)] }),
        "geo_operator": .array(operators.map { ["geo_operator": .string($0.0), "geo_country": .string($0.1)] }),
        "type": .array(unique(offers.map(\.type.rawValue)).map(JSONValue.string)),
        "protocol": .array(unique(offers.flatMap { $0.protocol.map(\.rawValue) }).map(JSONValue.string)),
    ])
}

private func tariffs(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    let offers = inStock(state, queryFilter(req)).map { state.offers[$0] }
    return .ok(
        .array(
            mockPeriods.compactMap { p in
                minPrice(offers, p).map { ["period": .int(p), "price": .string(fromCents($0))] }
            }))
}

private func order(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    let body = req.object
    var errors = ValidationErrors()
    let f = bodyFilter(body, &errors)
    let p = period(body["period"], &errors)
    let cents = price(body["price"], &errors)
    guard errors.isEmpty, let p else { return .invalid(errors) }

    let offers = inStock(state, f)
    let min = minPrice(offers.map { state.offers[$0] }, p)
    guard let index = offers.first(where: { offerPrice(state.offers[$0], p) == min }), min == cents else {
        return .fail(400, "No proxies available to order")
    }
    guard state.balance >= cents else { return .fail(400, "Low Balance") }
    let proxy = state.buy(index, period: p, price: cents, protocol: pickProtocol(state.offers[index], f))
    return .ok(proxyView(proxy), 201)
}

private func proxies(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    let expired = req.one("expired")
    if let expired, expired != "0", expired != "1" {
        return .invalid("expired", "The selected expired is invalid.")
    }
    let s = state
    return .ok(.array(s.orderList.filter { expired == "1" ? !s.active($0) : s.active($0) }.map(proxyView)))
}

private func validateFreqs(_ o: MockOrder, _ body: [String: JSONValue], _ errors: inout ValidationErrors) {
    if let ipFreq = body["rotate_ip_freq"] {
        if case .int(let n) = ipFreq {
            if n > 60 {
                errors["rotate_ip_freq"] = ["The rotate ip freq must not be greater than 60."]
            } else if n < 0 {
                errors["rotate_ip_freq"] = ["The rotate ip freq must be at least 0."]
            }
        } else {
            errors["rotate_ip_freq"] = ["The rotate ip freq field must be an integer."]
        }
    }
    if let cityFreq = body["rotate_city_freq"] {
        if let n = intIn(cityFreq, cityFreqs) {
            if n != 0 && !o.cityRotation {
                errors["rotate_city_freq"] = ["Proxy does not support server rotation within the city."]
            }
        } else {
            errors["rotate_city_freq"] = ["The selected rotate city freq is invalid."]
        }
    }
}

private func applyFreqs(_ state: MockState, _ o: inout MockOrder, _ body: [String: JSONValue]) {
    if let n = body["rotate_ip_freq"]?.intValue { o.rotateIpFreq = n }
    if let n = body["rotate_city_freq"]?.intValue { o.rotateCityFreq = n }
    o.updatedAt = state.now
}

private func updateProxy(_ state: inout MockState, _ req: MockRequest, _ o: inout MockOrder) -> MockReply {
    let body = req.object
    var errors = ValidationErrors()
    validateFreqs(o, body, &errors)
    guard errors.isEmpty else { return .invalid(errors) }
    guard state.active(o) else { return .fail(400, "Proxy expired.") }
    applyFreqs(state, &o, body)
    return .ok(proxyView(o))
}

private func rotateCity(_ state: inout MockState, _ req: MockRequest, _ o: inout MockOrder) -> MockReply {
    guard o.cityRotation else { return .fail(400, "Proxy does not support server rotation within the city.") }
    guard state.active(o) else { return .fail(400, "Order is not on sale") }
    if let wait = cooldown(state, o.rotatedCityAt, 180) { return wait }
    o.rotatedCityAt = state.now
    return .ok(["message": "Proxy server within the city will be changed soon."], 202)
}

private func fingerprintProfiles(_ state: inout MockState, _ req: MockRequest, _ o: inout MockOrder) -> MockReply {
    guard o.type == .private else { return .fail(400, "Provider doesn't support fingerprint.") }
    return .ok(["profiles": .array(mockFingerprints.map(JSONValue.string)), "current": optional(o.fingerprint)])
}

private func setFingerprint(_ state: inout MockState, _ req: MockRequest, _ o: inout MockOrder) -> MockReply {
    guard let value = req.object["fingerprint"] else {
        return .invalid("fingerprint", "The fingerprint field must be present.")
    }
    guard o.type == .private else {
        return value == .null
            ? .fail(400, "Provider doesn't support fingerprint.")
            : .invalid("fingerprint", "Provider doesn't support fingerprint.")
    }
    if value != .null, !mockFingerprints.contains(value.stringValue ?? "") {
        return .invalid("fingerprint", "Invalid fingerprint value.")
    }
    guard state.active(o) else { return .fail(400, "Order is not on sale") }
    o.fingerprint = value.stringValue
    o.updatedAt = state.now
    return MockReply(status: 204)
}

private func rotateByToken(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    let token = req.object["token"] ?? query(req.one("token"))
    if isBlank(token) { return .invalid("token", "The token field is required.") }
    guard let text = token?.stringValue else { return .invalid("token", "The token field must be a string.") }
    guard text.count == 64 else { return .invalid("token", "The token field must be 64 characters.") }
    guard let o = state.orders.values.first(where: { $0.token == text }), state.active(o) else {
        return .fail(400, "Proxy expired or doesn't exist.")
    }
    if let wait = cooldown(state, o.rotatedByTokenAt, 120) { return wait }
    state.orders[o.id]?.rotatedByTokenAt = state.now
    return .ok(["message": "Proxy IP-address will be rotated soon."], 202)
}

// MARK: - sale

private func catalog(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    let types: [ProxyType] = [.shared, .private]
    func price(_ country: String, _ type: ProxyType, _ periods: [Int]) -> JSONValue {
        let offers = state.offers.filter { $0.country == country && $0.type == type && $0.stock > 0 }
        return periods.compactMap { minPrice(offers, $0) }.min().map { .string(fromCents($0)) } ?? .null
    }
    func prices(_ country: String, _ periods: [Int]) -> JSONValue {
        .array(types.map { ["type": .string($0.rawValue), "price": price(country, $0, periods)] })
    }
    return .ok(
        .array(
            unique(state.offers.map(\.country)).map { country in
                [
                    "country": .string(country),
                    "types": prices(country, [1, 7, 30]),
                    "periods": .array([1, 7, 30].map { ["period": .int($0), "types": prices(country, [$0])] }),
                ]
            }))
}

private func countries(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    .ok(["data": .array(unique(state.offers.map(\.country)).sorted().map(JSONValue.string))])
}

private func pools(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    var errors = ValidationErrors()
    let p = period(query(req.one("period")), &errors, required: false)
    let rotation = req.one("city_rotation")
    if let rotation, !boolAny.contains(rotation) {
        errors["city_rotation"] = ["The city rotation field must be true or false."]
    }
    guard errors.isEmpty else { return .invalid(errors) }
    var f = queryFilter(req)
    f.cityRotation = rotation.map { boolTrue.contains($0) } ?? false

    struct Item {
        var country: String
        var type: ProxyType
        var count: Int
        var cents: Int
        var period: Int
    }
    var items: [Item] = []
    for per in p.map({ [$0] }) ?? mockPeriods {
        for o in inStock(state, f).map({ state.offers[$0] }) {
            guard let cents = offerPrice(o, per) else { continue }
            if let i = items.firstIndex(where: {
                $0.period == per && $0.country == o.country && $0.type == o.type && $0.cents == cents
            }) {
                items[i].count += o.stock
            } else {
                items.append(Item(country: o.country, type: o.type, count: o.stock, cents: cents, period: per))
            }
        }
    }
    return .ok([
        "data": .array(
            items.map {
                [
                    "filters": ["geo_country": .string($0.country), "type": .string($0.type.rawValue)],
                    "count": .int($0.count), "price": .string(fromCents($0.cents)), "period": .int($0.period),
                ]
            })
    ])
}

/// In-stock offer indexes of the pool with exactly `cents` for `period`, and their total stock.
private func pool(_ state: MockState, _ f: WireFilter, _ period: Int, _ cents: Int) -> (offers: [Int], stock: Int) {
    let offers = inStock(state, f).filter { offerPrice(state.offers[$0], period) == cents }
    return (offers, offers.reduce(0) { $0 + state.offers[$1].stock })
}

private func offer(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    var errors = ValidationErrors()
    let type = req.one("filters[type]").flatMap { $0.isEmpty ? nil : $0 }
    if type == nil {
        errors["filters.type"] = ["The filters.type field is required."]
    } else if ProxyType(rawValue: type ?? "") == nil {
        errors["filters.type"] = ["The selected filters.type is invalid."]
    }
    let p = period(query(req.one("period")), &errors)
    let cents = price(query(req.one("price")), &errors)
    let countRaw = req.one("count")
    let count = intIn(query(countRaw), Array(1...10))
    if countRaw == nil {
        errors["count"] = ["The count field is required."]
    } else if count == nil {
        errors["count"] = ["The count field must be between 1 and 10."]
    }
    guard errors.isEmpty, let type = type.flatMap(ProxyType.init(rawValue:)), let p, let count else {
        return .invalid(errors)
    }

    var f = queryFilter(req, prefix: "filters")
    f.lists["type"] = [type.rawValue]
    f.cityRotation = req.one("filters[city_rotation]").map { boolTrue.contains($0) } ?? false
    let found = pool(state, f, p, cents)
    guard found.stock >= count else { return .fail(400, "No proxies available to order") }
    let offers = found.offers.map { state.offers[$0] }
    let isPrivate = type == .private
    return .ok([
        "geo_city": .array(unique(offers.map(\.city)).map(JSONValue.string)),
        "geo_operator": .array(unique(offers.map(\.operator)).map(JSONValue.string)),
        "rotate": isPrivate ? ["configurable": true, "freq": .null] : ["configurable": false, "freq": [5, 10, 15]],
        "network": ["4g"],
        "vpn": false,
        "fingerprint_supported": .bool(isPrivate),
    ])
}

/// Body of `sale/order` and `deferred-orders`: filters, period, price, showcase ids.
private func saleBody(_ req: MockRequest) -> (filter: WireFilter, period: Int?, cents: Int, errors: ValidationErrors) {
    let body = req.object
    var errors = ValidationErrors()
    let f = bodyFilter(body, &errors)
    let p = period(body["period"], &errors)
    let cents = price(body["price"], &errors)
    let hasProxy = !isBlank(body["proxy_id"])
    let hasShop = !isBlank(body["referrer_shop_id"])
    if hasProxy && !hasShop {
        errors["referrer_shop_id"] = ["The referrer shop id field is required when proxy id is present."]
    }
    if hasShop && !hasProxy {
        errors["proxy_id"] = ["The proxy id field is required when referrer shop id is present."]
    }
    // Showcases are not modelled: no proxy belongs to a seller.
    if hasProxy && hasShop { errors["proxy_id"] = ["The proxy_id is invalid."] }
    return (f, p, cents, errors)
}

private func saleOrder(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    let (f, p, cents, errors) = saleBody(req)
    guard errors.isEmpty, let p else { return .invalid(errors) }
    guard let index = pool(state, f, p, cents).offers.first, cents >= minPriceCents else {
        return .fail(400, "No proxies available to order")
    }
    guard state.balance >= cents else { return .fail(400, "Insufficient funds.") }
    let order = state.buy(index, period: p, price: cents, protocol: pickProtocol(state.offers[index], f))
    return .ok(["data": orderView(order)], 201)
}

private func batchOrder(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    let body = req.object
    var errors = ValidationErrors()
    let f = bodyFilter(body, &errors)
    let p = period(body["period"], &errors)
    let cents = price(body["price"], &errors)
    let count = intIn(body["count"], Array(2...10))
    if body["count"] == nil {
        errors["count"] = ["The count field is required."]
    } else if count == nil {
        errors["count"] = ["The count field must be between 2 and 10."]
    }
    guard errors.isEmpty, let p, let count else { return .invalid(errors) }

    let found = pool(state, f, p, cents)
    guard found.stock >= count, cents >= minPriceCents else { return .fail(400, "No proxies available to order") }
    guard state.balance >= cents * count else { return .fail(400, "Insufficient funds.") }
    // The real job runs in the background; the mock buys all `count` at once (all or nothing).
    let batch = state.nextID()
    state.batches[batch] = state.now
    for _ in 0..<count {
        guard let index = found.offers.first(where: { state.offers[$0].stock > 0 }) else { break }
        _ = state.buy(
            index, period: p, price: cents, protocol: pickProtocol(state.offers[index], f), batchOrderId: batch)
    }
    return .ok(
        [
            "data": [
                "id": .int(batch), "user_id": .int(mockUserID), "filters": f.stored, "period": .int(p),
                "price": .string(fromCents(cents)), "count": .int(count), "status": "new",
                "created_at": .string(iso(state.now)), "updated_at": .string(iso(state.now)),
            ]
        ], 201)
}

private func subscriptionView(_ s: MockSubscription) -> JSONValue {
    [
        "id": .int(s.id), "user_id": .int(mockUserID), "email": .string(s.email), "filters": s.filters,
        "period": optional(s.period), "check_at": .null, "satisfied_at": .null, "created_at": .string(iso(s.at)),
        "updated_at": .string(iso(s.at)),
    ]
}

private func subscribe(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    let body = req.object
    var errors = ValidationErrors()
    let f = bodyFilter(body, &errors)
    let p = period(body["period"], &errors, required: false)
    let email = body["email"]
    if isBlank(email) {
        errors["email"] = ["The email field is required."]
    } else if !isEmail(email?.stringValue ?? "") {
        errors["email"] = ["The email field must be a valid email address."]
    }
    guard errors.isEmpty, let email = email?.stringValue else { return .invalid(errors) }

    let stocked = inStock(state, f).contains { i in
        p.map { offerPrice(state.offers[i], $0) != nil } ?? !state.offers[i].prices.isEmpty
    }
    if stocked { return .fail(400, "Proxy in stock") }
    let filters = f.stored
    if let same = state.subscriptions.first(where: { $0.email == email && $0.period == p && $0.filters == filters }) {
        return .ok(["data": subscriptionView(same)])
    }
    if state.subscriptions.count >= maxSubscriptions {
        return .fail(429, "The limit of 25 active subscriptions has been reached")
    }
    let sub = MockSubscription(id: state.nextID(), email: email, filters: filters, period: p, at: state.now)
    state.subscriptions.append(sub)
    return .ok(["data": subscriptionView(sub)], 201)
}

/// `local@domain`: no spaces, exactly one `@` with text on both sides.
private func isEmail(_ text: String) -> Bool {
    let parts = text.split(separator: "@", omittingEmptySubsequences: false)
    return parts.count == 2 && parts.allSatisfy { !$0.isEmpty } && !text.contains { $0.isWhitespace }
}

private func deferredView(_ d: MockDeferred) -> JSONValue {
    [
        "id": .int(d.id), "user_id": .int(mockUserID), "payment_order_id": .null, "shop_user_id": .null,
        "proxy_id": .null, "filters": d.filters, "period": .int(d.period), "price": .string(fromCents(d.price)),
        "test_allow_real": false,
        // Nothing links it to a top-up in the mock, so it stays `new`.
        "status": "new", "order_id": .null, "created_at": .string(iso(d.at)), "updated_at": .string(iso(d.at)),
    ]
}

private func deferredOrders(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    let status = req.one("status")
    let recent = req.one("recent")
    var errors = ValidationErrors()
    if let status, DeferredOrderStatus(rawValue: status) == nil {
        errors["status"] = ["The selected status is invalid."]
    }
    if let recent, recent != "0", recent != "1" { errors["recent"] = ["The recent field must be true or false."] }
    guard errors.isEmpty else { return .invalid(errors) }
    let now = state.now
    let list = state.deferred.filter { d in
        (status == nil || status == "new") && (recent != "1" || now - d.at <= 30 * 60)
    }
    return .ok(["data": .array(list.map(deferredView))])
}

private func createDeferredOrder(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    let (f, p, cents, errors) = saleBody(req)
    guard errors.isEmpty, let p else { return .invalid(errors) }
    guard !pool(state, f, p, cents).offers.isEmpty else { return .fail(400, "No proxies available to order") }
    let d = MockDeferred(id: state.nextID(), filters: f.stored, period: p, price: cents, at: state.now)
    state.deferred.append(d)
    return .ok(["data": deferredView(d)], 201)
}

// MARK: - orders

private func listOrders(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    var errors = ValidationErrors()
    var bounds: [String: Int] = [:]
    for key in ["from", "to"] {
        guard let value = req.one(key) else { continue }
        if let t = parseTime(value) {
            bounds[key] = t
        } else {
            errors[key] = ["The \(key) field must be a valid date."]
        }
    }
    guard errors.isEmpty else { return .invalid(errors) }
    let page = max(1, req.one("page").flatMap { Int($0) } ?? 1)
    let all = state.orderList.filter { o in
        o.startAt >= bounds["from", default: Int.min] && o.startAt <= bounds["to", default: Int.max]
    }.sorted { $0.id > $1.id }
    let total = all.count
    let lastPage = max(1, (total + perPage - 1) / perPage)
    let start = min((page - 1) * perPage, total)
    let data = all[start..<min(start + perPage, total)].map(buyerOrderView)
    let path = "\(site)v1/orders/buyer"
    func url(_ n: Int) -> JSONValue { .string("\(path)?page=\(n)") }
    let pages: [JSONValue] = (1...lastPage).map {
        ["url": url($0), "label": .string(String($0)), "page": .int($0), "active": .bool($0 == page)]
    }
    let prev: JSONValue = page > 1 ? url(page - 1) : .null
    let next: JSONValue = page < lastPage ? url(page + 1) : .null
    return .ok([
        "data": .array(data),
        "links": ["first": url(1), "last": url(lastPage), "prev": prev, "next": next],
        "meta": [
            "current_page": .int(page),
            "from": data.isEmpty ? .null : .int((page - 1) * perPage + 1),
            "last_page": .int(lastPage),
            "links": .array(
                [
                    [
                        "url": prev, "label": "&laquo; Previous", "page": page > 1 ? .int(page - 1) : .null,
                        "active": false,
                    ]
                ]
                    + pages
                    + [
                        [
                            "url": next, "label": "Next &raquo;", "page": page < lastPage ? .int(page + 1) : .null,
                            "active": false,
                        ]
                    ]
            ),
            "path": .string(path),
            "per_page": .int(perPage),
            "to": data.isEmpty ? .null : .int((page - 1) * perPage + data.count),
            "total": .int(total),
        ],
    ])
}

private func updateOrder(_ state: inout MockState, _ req: MockRequest, _ o: inout MockOrder) -> MockReply {
    let body = req.object
    var errors = ValidationErrors()
    validateFreqs(o, body, &errors)
    let prolong = body["prolong_period"]
    if let prolong, prolong != .null, intIn(prolong, o.periods) == nil {
        errors["prolong_period"] = ["The selected renewal period is not available."]
    }
    guard errors.isEmpty else { return .invalid(errors) }
    guard state.active(o) else { return .fail(400, "Proxy expired.") }
    applyFreqs(state, &o, body)
    if let prolong { o.prolongPeriod = prolong.intValue }
    return .ok(["data": orderView(o)])
}

private func rotateOrder(_ state: inout MockState, _ req: MockRequest, _ o: inout MockOrder) -> MockReply {
    guard state.active(o) else { return .fail(400, "Order is not on sale") }
    if let wait = cooldown(state, o.rotatedByOrderAt, 60) { return wait }
    o.rotatedByOrderAt = state.now
    return .ok(["rotate_ip_available_in": 60], 202)
}

private func notOnSale(_ state: MockState, _ o: MockOrder) -> MockReply? {
    state.active(o) ? nil : .fail(400, "Order is not on sale")
}

private func credentials(_ state: inout MockState, _ req: MockRequest, _ o: inout MockOrder) -> MockReply {
    notOnSale(state, o)
        ?? .ok([
            "data": [
                "protocol": .string(o.protocol.rawValue), "host": .string(o.host), "port": .int(o.port),
                "login": .string(o.login), "password": .string(o.password),
            ]
        ])
}

private func externalIp(_ state: inout MockState, _ req: MockRequest, _ o: inout MockOrder) -> MockReply {
    notOnSale(state, o) ?? .ok(["ip": .string("192.0.2.\(o.id % 256)")])
}

private func vpnConfig(_ state: inout MockState, _ req: MockRequest, _ o: inout MockOrder) -> MockReply {
    notOnSale(state, o)
        ?? MockReply(
            status: 200, text: "client\ndev tun\nproto udp\nremote \(o.host) 1194\nauth-user-pass\n",
            headers: [
                "Content-Type": "text/plain; charset=UTF-8",
                "Content-Disposition": "attachment; filename=\"config.ovpn\"",
            ])
}

private func changeProtocol(_ state: inout MockState, _ req: MockRequest, _ o: inout MockOrder) -> MockReply {
    let value = req.object["protocol"]
    if value == nil || value == .null { return .invalid("protocol", "The protocol field is required.") }
    guard let to = value?.stringValue.flatMap(ProxyProtocol.init(rawValue:)), to != o.protocol else {
        return .invalid("protocol", "The selected protocol is invalid.")
    }
    guard state.active(o), o.protocols.contains(to), o.protocolChanges < 2 else {
        return .fail(400, "Protocol change is not available.")
    }
    let changes: JSONValue = [
        "protocol": ["from": .string(o.protocol.rawValue), "to": .string(to.rawValue)],
        "port": ["from": .int(o.port), "to": .int(o.port + 10_000)],
    ]
    o.protocol = to
    o.port += 10_000
    o.protocolChanges += 1
    o.updatedAt = state.now
    let id = state.nextID()
    return .ok(
        [
            "data": [
                "id": .int(id), "order_id": .int(o.id), "changes": changes, "created_at": .string(iso(state.now)),
                "updated_at": .string(iso(state.now)),
            ]
        ], 201)
}

private func recoveryView(_ r: MockRecovery) -> JSONValue {
    [
        "id": .int(r.id), "order_id": .int(r.orderId), "replace_allowed": .bool(r.replaceAllowed),
        "state": "postcheck", "precheck": false, "reboot": "success", "postcheck": true, "replace": .null,
        "replace_changes": .null,
        // The mock recovers at once: the reboot helps.
        "status": "success", "ticket_id": .null, "available_in": 0, "created_at": .string(iso(r.at)),
        "updated_at": .string(iso(r.at)),
    ]
}

private func recover(_ state: inout MockState, _ req: MockRequest, _ o: inout MockOrder) -> MockReply {
    let allowed = req.object["replace_allowed"]
    if allowed == nil || allowed == .null {
        return .invalid("replace_allowed", "The replace allowed field is required.")
    }
    guard case .bool(let replaceAllowed)? = allowed else {
        return .invalid("replace_allowed", "The replace allowed field must be true or false.")
    }
    guard o.type == .private else { return .fail(400, "Recovery is not supported.") }
    guard state.active(o) else { return .fail(400, "Order is not on sale") }
    let r = MockRecovery(id: state.nextID(), orderId: o.id, replaceAllowed: replaceAllowed, at: state.now)
    state.recoveries[r.id] = r
    return .ok(["data": recoveryView(r)], 201)
}

private func recovery(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    guard let r = id.flatMap({ state.recoveries[$0] }) else { return .notFound("ProxyRecovery") }
    return .ok(["data": recoveryView(r)])
}

private func feedback(_ state: inout MockState, _ req: MockRequest, _ o: inout MockOrder) -> MockReply {
    let body = req.object
    var errors = ValidationErrors()
    var rating: Bool?
    if let value = body["rating"] {
        switch value {
        case .bool(true), .int(1), .string("1"): rating = true
        case .bool(false), .int(0), .string("0"): rating = false
        default: errors["rating"] = ["The rating field must be true or false."]
        }
    }
    let review = body["review"]
    if let review, !(review.stringValue.map { (4...255).contains($0.count) } ?? false) {
        errors["review"] = ["The review field must be between 4 and 255 characters."]
    }
    guard errors.isEmpty else { return .invalid(errors) }
    let existing = state.feedback[o.id]
    var fb =
        existing
        ?? MockFeedback(
            id: state.nextID(), orderId: o.id, rating: nil, review: nil, createdAt: state.now, updatedAt: state.now)
    if let rating { fb.rating = rating }
    if let review { fb.review = review.stringValue }
    fb.updatedAt = state.now
    state.feedback[o.id] = fb
    let data: JSONValue = [
        "id": .int(fb.id), "order_id": .int(o.id), "rating": fb.rating.map(JSONValue.bool) ?? .null,
        "review": optional(fb.review), "created_at": .string(iso(fb.createdAt)),
        "updated_at": .string(iso(fb.updatedAt)),
    ]
    return .ok(["data": data], existing == nil ? 201 : 200)
}

// MARK: - account

/// Cents as a JSON number of USD (`250` → `2.5`).
private func usd(_ cents: Int) -> JSONValue {
    cents % 100 == 0 ? .int(cents / 100) : .double(Double(cents) / 100)
}

private func payment(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    let spent = state.orders.values.reduce(0) { $0 + $1.price }
    return .ok([
        "data": [
            "payment": [
                "id": .int(mockUserID), "id_user": .int(mockUserID), "spent": usd(spent), "income_usd": 0,
                "income_now": 0, "created_at": .string(iso(state.now)), "updated_at": .string(iso(state.now)),
                "balance": usd(state.balance),
            ],
            "bonus": .null,
        ]
    ])
}

private func checkBalance(_ state: inout MockState, _ req: MockRequest, _ id: Int?) -> MockReply {
    var errors = ValidationErrors()
    let cents = price(query(req.one("price")), &errors)
    let countRaw = req.one("count")
    let count = intIn(query(countRaw), Array(1...10))
    if countRaw == nil {
        errors["count"] = ["The count field is required."]
    } else if count == nil {
        errors["count"] = ["The count field must be between 1 and 10."]
    }
    guard errors.isEmpty, let count else { return .invalid(errors) }
    let total = cents * count
    let enough = state.balance >= total
    let usage = enough ? total : max(state.balance, 0)
    return .ok([
        "data": [
            "enough": .bool(enough),
            "lack": .string(fromCents(enough ? 0 : total - max(state.balance, 0))),
            "bonus_usage": "0.00", "bonus_left": "0.00", "bonus_credit": "0.00",
            "balance_usage": .string(fromCents(usage)),
            "balance_left": .string(fromCents(state.balance - usage)),
        ]
    ])
}

// MARK: - routing

typealias MockHandler = (inout MockState, MockRequest, Int?) -> MockReply
typealias MockOrderHandler = (inout MockState, MockRequest, inout MockOrder) -> MockReply

/// Wraps a handler of one order: 404 for an unknown id; the changed order is stored back.
private func withOrder(_ handler: @escaping MockOrderHandler) -> MockHandler {
    { state, req, id in
        guard let id, var order = state.orders[id] else { return .notFound() }
        let reply = handler(&state, req, &order)
        if state.orders[id] != nil { state.orders[id] = order }
        return reply
    }
}

struct MockRoute {
    var methods: [String]
    /// Path segments; `{id}` matches a positive integer.
    var pattern: [Substring]
    var handler: MockHandler
    /// Answers without a bearer token.
    var isPublic = false

    init(_ methods: [String], _ pattern: String, isPublic: Bool = false, _ handler: @escaping MockHandler) {
        self.methods = methods
        self.pattern = pattern.split(separator: "/")
        self.handler = handler
        self.isPublic = isPublic
    }

    /// `nil` when the path does not match; else the `{id}` of the path, if any.
    func match(_ path: String) -> Int?? {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == pattern.count else { return nil }
        var id: Int?
        for (segment, expected) in zip(segments, pattern) {
            if expected == "{id}" {
                guard !segment.isEmpty, segment.allSatisfy(isDigit), let n = Int(segment) else { return nil }
                id = n
            } else if segment != expected {
                return nil
            }
        }
        return .some(id)
    }
}

/// Built per request: a computed list of closures needs no global, concurrency-checked storage.
var mockRoutes: [MockRoute] {
    [
        // Client API
        MockRoute(["GET"], "client/v1/balance", balance),
        MockRoute(["GET"], "client/v1/filters", filters),
        MockRoute(["GET"], "client/v1/tariffs", tariffs),
        MockRoute(["POST"], "client/v1/order", order),
        MockRoute(["GET"], "client/v1/proxies", proxies),
        MockRoute(["GET"], "client/v1/proxies/{id}", withOrder { _, _, o in .ok(proxyView(o)) }),
        MockRoute(["PUT"], "client/v1/proxies/{id}", withOrder(updateProxy)),
        MockRoute(["POST"], "client/v1/proxies/{id}/rotate-city", withOrder(rotateCity)),
        MockRoute(["GET"], "client/v1/proxies/{id}/fingerprint-profiles", withOrder(fingerprintProfiles)),
        MockRoute(["PUT"], "client/v1/proxies/{id}/fingerprint", withOrder(setFingerprint)),
        MockRoute(["GET", "POST", "PUT"], "client/v1/rotate", isPublic: true, rotateByToken),

        // api/v1: sale
        MockRoute(["GET"], "v1/sale/catalog", isPublic: true, catalog),
        MockRoute(["GET"], "v1/sale/countries", isPublic: true, countries),
        MockRoute(["GET"], "v1/sale/pools", pools),
        MockRoute(["GET"], "v1/sale/offer", offer),
        MockRoute(["POST"], "v1/sale/order", saleOrder),
        MockRoute(["POST"], "v1/sale/batchOrder", batchOrder),
        MockRoute(["POST"], "v1/sale/order/subscriptions", subscribe),
        MockRoute(["GET"], "v1/deferred-orders", deferredOrders),
        MockRoute(["POST"], "v1/deferred-orders", createDeferredOrder),

        // api/v1: orders
        MockRoute(["GET"], "v1/orders/buyer", listOrders),
        MockRoute(["PUT"], "v1/orders/{id}", withOrder(updateOrder)),
        MockRoute(["POST"], "v1/orders/{id}/rotate", withOrder(rotateOrder)),
        MockRoute(["GET"], "v1/orders/{id}/credentials", withOrder(credentials)),
        MockRoute(["GET"], "v1/orders/{id}/external-ip", withOrder(externalIp)),
        MockRoute(["GET"], "v1/orders/{id}/vpn-config", withOrder(vpnConfig)),
        MockRoute(["POST"], "v1/orders/{id}/protocol-change", withOrder(changeProtocol)),
        MockRoute(["POST"], "v1/orders/{id}/recover", withOrder(recover)),
        MockRoute(["GET"], "v1/proxy-recoveries/{id}", recovery),
        MockRoute(["POST"], "v1/orders/{id}/feedback", withOrder(feedback)),

        // api/v1: account
        MockRoute(["GET"], "v1/user/payment", payment),
        MockRoute(["GET"], "v1/user/payment/check-balance", checkBalance),
        MockRoute(["GET"], "v1/config/periods") { _, _, _ in .ok(["data": .array(mockPeriods.map(JSONValue.int))]) },
        MockRoute(["GET"], "v1/config/fee") { _, _, _ in
            .ok(["data": ["percent": .int(feePercent), "min": .string(fromCents(minPriceCents))]])
        },
    ]
}

/// Default body of a status queued by `failNext` without a body.
func mockDefaultBody(_ status: Int) -> JSONValue {
    let messages = [
        400: "Bad Request", 401: "Unauthenticated.", 403: "This action is unauthorized.", 404: "Order not found.",
        429: "Too Many Attempts.", 456: "Banned", 500: "Server Error",
    ]
    if status == 422 { return ["message": "The given data was invalid.", "errors": [:]] }
    if (200..<300).contains(status) { return [:] }
    return ["message": .string(messages[status] ?? "Error")]
}
