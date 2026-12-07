/// Shared types of the API (proxy type, protocol, filters) and the client-side normalisation of server quirks.

/// Decimal string with 2 fraction digits, USD, e.g. `"2.50"`. Money is never converted to a floating-point number.
public typealias Money = String

/// Type of a proxy.
public enum ProxyType: String, Sendable, Hashable, Codable, CaseIterable {
    case `private`
    case shared
}

/// Protocol of a proxy.
public enum ProxyProtocol: String, Sendable, Hashable, Codable, CaseIterable {
    case http
    case socks5
}

/// Proxy filters of `client.filters`, `client.tariffs` and `sale.pools`. Every list: empty = any value.
public struct ProxyFilter: Sendable, Hashable {
    /// Countries, uppercase ISO 3166-1 alpha-2 (`geo_country`).
    public var geoCountry: [String]
    /// Region names (`geo_region`).
    public var geoRegion: [String]
    /// City names (`geo_city`).
    public var geoCity: [String]
    /// Mobile operator names (`geo_operator`).
    public var geoOperator: [String]
    public var type: [ProxyType]
    public var `protocol`: [ProxyProtocol]

    public init(
        geoCountry: [String] = [], geoRegion: [String] = [], geoCity: [String] = [], geoOperator: [String] = [],
        type: [ProxyType] = [], protocol: [ProxyProtocol] = []
    ) {
        self.geoCountry = geoCountry
        self.geoRegion = geoRegion
        self.geoCity = geoCity
        self.geoOperator = geoOperator
        self.type = type
        self.protocol = `protocol`
    }

    /// Wire key → values, in the API's order; empty lists are dropped.
    var wire: [(String, [String])] {
        [
            ("geo_country", geoCountry), ("geo_region", geoRegion), ("geo_city", geoCity),
            ("geo_operator", geoOperator), ("type", type.map(\.rawValue)), ("protocol", `protocol`.map(\.rawValue)),
        ].filter { !$0.1.isEmpty }
    }

    /// Query items: `geo_country[]=US&geo_country[]=DE`, keys under `prefix` when given (`filters[geo_country][]`).
    func query(prefix: String? = nil) -> Query {
        wire.flatMap { key, values in
            values.map { (prefix.map { "\($0)[\(key)][]" } ?? "\(key)[]", Optional($0)) }
        }
    }
}

/// Filters of a purchase: ``ProxyFilter`` plus `cityRotation` (`true` — only proxies with city rotation).
public struct OrderFilter: Sendable, Hashable {
    public var geoCountry: [String]
    public var geoRegion: [String]
    public var geoCity: [String]
    public var geoOperator: [String]
    public var type: [ProxyType]
    public var `protocol`: [ProxyProtocol]
    /// `true` — only proxies with server rotation within the city; `nil` — not sent.
    public var cityRotation: Bool?

    public init(
        geoCountry: [String] = [], geoRegion: [String] = [], geoCity: [String] = [], geoOperator: [String] = [],
        type: [ProxyType] = [], protocol: [ProxyProtocol] = [], cityRotation: Bool? = nil
    ) {
        self.geoCountry = geoCountry
        self.geoRegion = geoRegion
        self.geoCity = geoCity
        self.geoOperator = geoOperator
        self.type = type
        self.protocol = `protocol`
        self.cityRotation = cityRotation
    }

    var lists: ProxyFilter {
        ProxyFilter(
            geoCountry: geoCountry, geoRegion: geoRegion, geoCity: geoCity, geoOperator: geoOperator, type: type,
            protocol: `protocol`)
    }

    /// `{"geo_country": [...], …, "city_rotation": false}`; `nil` when nothing is set (the key is omitted then).
    var body: JSONValue? {
        var object: [String: JSONValue] = [:]
        for (key, values) in lists.wire { object[key] = .array(values.map(JSONValue.string)) }
        if let cityRotation { object["city_rotation"] = .bool(cityRotation) }
        return object.isEmpty ? nil : .object(object)
    }
}

/// Filters of `sale.offer`: `type` is a single required value there.
public struct OfferFilter: Sendable, Hashable {
    public var type: ProxyType
    public var geoCountry: [String]
    public var geoRegion: [String]
    public var geoCity: [String]
    public var geoOperator: [String]
    public var `protocol`: [ProxyProtocol]
    public var cityRotation: Bool?

    public init(
        type: ProxyType, geoCountry: [String] = [], geoRegion: [String] = [], geoCity: [String] = [],
        geoOperator: [String] = [], protocol: [ProxyProtocol] = [], cityRotation: Bool? = nil
    ) {
        self.type = type
        self.geoCountry = geoCountry
        self.geoRegion = geoRegion
        self.geoCity = geoCity
        self.geoOperator = geoOperator
        self.protocol = `protocol`
        self.cityRotation = cityRotation
    }

    /// `filters[geo_country][]=US&filters[city_rotation]=1&filters[type]=shared`.
    var query: Query {
        let lists = ProxyFilter(
            geoCountry: geoCountry, geoRegion: geoRegion, geoCity: geoCity, geoOperator: geoOperator,
            protocol: `protocol`)
        return lists.query(prefix: "filters") + [
            ("filters[city_rotation]", cityRotation.map(flag)), ("filters[type]", type.rawValue),
        ]
    }
}

/// A list the server may send as an object with numeric keys (`{"0":"RU","2":"BG"}`): its values, in key order.
struct ListOrObject<Element: Decodable>: Decodable {
    let values: [Element]

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            values = []
        } else if let list = try? container.decode([Element].self) {
            values = list
        } else {
            let object = try container.decode([String: Element].self)
            values = object.keys.sorted { a, b in
                switch (Int(a), Int(b)) {
                case (let x?, let y?): return x < y
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return a < b
                }
            }.compactMap { object[$0] }
        }
    }
}
