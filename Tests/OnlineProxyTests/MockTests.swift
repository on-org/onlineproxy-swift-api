/// MockOnlineProxy through the real client: every operation, every control helper, errors and cooldowns.
import Foundation
import XCTest

@testable import OnlineProxy

final class MockTests: XCTestCase {
    /// A mock with one DE private proxy bought for a day.
    private func withProxy(_ mock: MockOnlineProxy? = nil) async throws -> (MockOnlineProxy, OnlineProxyClient, Proxy) {
        let mock = try mock ?? MockOnlineProxy()
        let client = mock.client()
        let proxy = try await client.client.order(filters: OrderFilter(geoCountry: ["DE"]), period: 1, price: "2.50")
        return (mock, client, proxy)
    }

    private func buyShared(_ client: OnlineProxyClient) async throws -> Proxy {
        try await client.client.order(filters: OrderFilter(geoCountry: ["US"]), period: 1, price: "0.90")
    }

    /// A raw request to the mock transport.
    private func raw(
        _ mock: MockOnlineProxy, _ method: String, _ path: String, body: JSONValue? = nil, token: Bool = true
    ) async throws -> TransportResponse {
        try await mock.send(
            TransportRequest(
                method: method, url: URL(string: "https://x.test/api/\(path)")!,
                headers: token ? ["Authorization": "Bearer mock-key"] : [:],
                body: try body.map { try JSONEncoder().encode($0) }, timeout: 30))
    }

    // MARK: - auth and transport

    func testAMissingOrWrongTokenIs401() async throws {
        let mock = try MockOnlineProxy()
        for key in ["nope", ""] {
            let error = await caught { try await mock.client(apiKey: key).client.balance() }
            XCTAssertEqual(
                error, .auth(APIError(status: 401, message: "Unauthenticated.", body: ["message": "Unauthenticated."])))
        }
    }

    func testRotateCatalogAndCountriesNeedNoToken() async throws {
        let mock = try MockOnlineProxy()
        let anon = mock.client(apiKey: "")
        let catalog = try await anon.sale.catalog()
        XCTAssertEqual(catalog.count, 2)
        let countries = try await anon.sale.countries()
        XCTAssertEqual(countries, ["DE", "US"])
        let rotate = await caught { try await anon.client.rotate(String(repeating: "t", count: 64)) }
        XCTAssertEqual(rotate?.status, 400)
        let pools = await caught { try await anon.sale.pools() }
        XCTAssertEqual(pools?.kind, "auth")
    }

    func testWorksAsTheTransportOfAClientBuiltByHandLogsRequests() async throws {
        let mock = try MockOnlineProxy(apiKey: "k", balance: "5.00")
        let client = OnlineProxyClient(apiKey: "k", lang: "de", transport: mock.transport)
        let balance = try await client.client.balance()
        XCTAssertEqual(balance, Balance(balance: "5.00"))
        _ = try await client.client.tariffs(ProxyFilter(geoCountry: ["DE"]))
        let requests = mock.requests
        XCTAssertEqual(requests.map(\.method), ["GET", "GET"])
        XCTAssertEqual(requests.map(\.path), ["client/v1/balance", "client/v1/tariffs"])
        XCTAssertEqual(requests.map(\.query), [["lang": ["de"]], ["geo_country[]": ["DE"], "lang": ["de"]]])
        XCTAssertEqual(requests[0].body, nil)
        XCTAssertEqual(requests[0].headers["authorization"], "Bearer k")
        XCTAssertEqual(requests[0].headers["accept"], "application/json")
    }

    func testAnUnknownRouteIsANonJSON404AWrongMethod405() async throws {
        let mock = try MockOnlineProxy()
        let missing = try await raw(mock, "GET", "nope")
        XCTAssertEqual(missing.status, 404)
        XCTAssertEqual(missing.header("content-type"), "text/html")
        let method = try await raw(mock, "DELETE", "client/v1/balance")
        XCTAssertEqual(method.status, 405)
        let error = await caught { try await mock.client().orders.recovery(1) }
        XCTAssertEqual(error?.kind, "notFound")
    }

    // MARK: - client API

    func testFiltersValuesOfOffersInStockGeoCountryAsAnObjectAboveTwoCountriesIsNormalized() async throws {
        let mock = try MockOnlineProxy()
        let client = mock.client()
        let all = try await client.client.filters()
        XCTAssertEqual(
            all,
            AvailableFilters(
                geoCountry: ["DE", "US"], geoRegion: ["Land Berlin", "New York"],
                geoCity: [
                    FilterCity(geoCity: "Berlin", geoCountry: "DE"), FilterCity(geoCity: "New York", geoCountry: "US"),
                ],
                geoOperator: [
                    FilterOperator(geoOperator: "Vodafone", geoCountry: "DE"),
                    FilterOperator(geoOperator: "Verizon", geoCountry: "US"),
                ],
                type: [.private, .shared], protocol: [.http, .socks5]))
        mock.addOffer(
            MockOffer(
                country: "GB", type: .shared, operator: "EE", city: "London", protocol: [.http], prices: [1: "1.00"],
                stock: 1))
        let response = try await raw(mock, "GET", "client/v1/filters")
        let json = try JSONDecoder().decode(JSONValue.self, from: response.body)
        XCTAssertEqual(json["geo_country"], ["0": "DE", "2": "US", "4": "GB"])
        var countries = try await client.client.filters().geoCountry
        XCTAssertEqual(countries, ["DE", "US", "GB"])
        countries = try await client.client.filters(ProxyFilter(type: [.shared], protocol: [.socks5])).geoCountry
        XCTAssertEqual(countries, ["US"])
        try mock.setStock("US", .shared, 0)
        countries = try await client.client.filters(ProxyFilter(type: [.shared])).geoCountry
        XCTAssertEqual(countries, ["GB"])
    }

    func testTariffsMinimumPricePerPeriodAmongMatchingOffers() async throws {
        let client = try MockOnlineProxy().client()
        var tariffs = try await client.client.tariffs()
        XCTAssertEqual(
            tariffs,
            [Tariff(period: 1, price: "0.90"), Tariff(period: 7, price: "5.00"), Tariff(period: 30, price: "18.00")])
        tariffs = try await client.client.tariffs(ProxyFilter(geoCountry: ["DE"]))
        XCTAssertEqual(
            tariffs,
            [Tariff(period: 1, price: "2.50"), Tariff(period: 7, price: "12.00"), Tariff(period: 30, price: "40.00")])
        tariffs = try await client.client.tariffs(ProxyFilter(geoCountry: ["FR"]))
        XCTAssertEqual(tariffs, [])
    }

    func testOrder201ProxyStockAndBalanceDownDeterministicToken() async throws {
        let (mock, client, proxy) = try await withProxy()
        XCTAssertEqual(
            proxy,
            Proxy(
                id: 1, login: "user1", password: "pass1", protocol: .http, host: "proxy1.mock.invalid", port: 10001,
                geoCountry: "DE", geoCity: "Berlin", geoOperator: "Vodafone", private: true,
                rotateIpUrl: "https://onlineproxy.io/api/client/v1/rotate?token=t" + String(repeating: "0", count: 62)
                    + "1",
                rotateIpFreq: 0, rotateIpFreqOptions: nil, cityRotation: true, rotateCityFreq: 0,
                startAt: "2026-01-01T00:00:00.000000Z", stopAt: "2026-01-02T00:00:00.000000Z"))
        XCTAssertEqual(mock.balance(), "97.50")
        let balance = try await client.client.balance()
        XCTAssertEqual(balance.balance, "97.50")
        XCTAssertEqual(mock.orders().count, 1)
        let socks = try await client.client.order(
            filters: OrderFilter(geoCountry: ["US"], protocol: [.socks5]), period: 7, price: "5.00")
        XCTAssertEqual(socks.protocol, .socks5)
        XCTAssertFalse(socks.private)
        XCTAssertFalse(socks.cityRotation)
    }

    func testOrder422ForMissingOrInvalidPeriodAndPrice400ForWrongPriceNoStockOrLowBalance() async throws {
        let mock = try MockOnlineProxy(balance: "1.00")
        let client = mock.client()
        let invalid = await caught { try await client.client.order(period: 0, price: "1") }
        XCTAssertEqual(invalid?.kind, "validation")
        XCTAssertEqual(invalid?.errors, ["period": ["The selected period is invalid."]])
        let response = try await raw(mock, "POST", "client/v1/order", body: [:])
        let missing = try JSONDecoder().decode(JSONValue.self, from: response.body)
        XCTAssertEqual(response.status, 422)
        XCTAssertEqual(missing["message"], "The period field is required. (and 1 more error)")
        XCTAssertNotNil(missing["errors"]?["period"])
        XCTAssertNotNil(missing["errors"]?["price"])
        let wrong = await caught {
            try await client.client.order(filters: OrderFilter(geoCountry: ["DE"]), period: 1, price: "2.40")
        }
        XCTAssertEqual(
            wrong,
            .api(
                APIError(
                    status: 400, message: "No proxies available to order",
                    body: ["message": "No proxies available to order"])))
        let low = await caught {
            try await client.client.order(filters: OrderFilter(geoCountry: ["DE"]), period: 1, price: "2.50")
        }
        XCTAssertEqual(low?.message, "Low Balance")
        try mock.setBalance("100.00")
        try mock.setStock("DE", .private, 0)
        let empty = await caught {
            try await client.client.order(filters: OrderFilter(geoCountry: ["DE"]), period: 1, price: "2.50")
        }
        XCTAssertEqual(empty?.status, 400)
    }

    func testProxiesProxyExpireAdvanceClockActiveVsFinished() async throws {
        let (mock, client, proxy) = try await withProxy()
        var list = try await client.client.proxies()
        XCTAssertEqual(list.map(\.id), [proxy.id])
        list = try await client.client.proxies(expired: true)
        XCTAssertEqual(list, [])
        mock.advanceClock(86_400)
        list = try await client.client.proxies()
        XCTAssertEqual(list, [])
        list = try await client.client.proxies(expired: true)
        XCTAssertEqual(list.map(\.id), [proxy.id])
        let one = try await client.client.proxy(proxy.id)
        XCTAssertEqual(one.id, proxy.id)
        let error = await caught { try await client.client.proxy(99) }
        XCTAssertEqual(error?.kind, "notFound")
        XCTAssertEqual(error?.message, "Order not found.")

        let second = try await client.client.order(filters: OrderFilter(geoCountry: ["DE"]), period: 1, price: "2.50")
        try mock.expire(second.id)
        list = try await client.client.proxies()
        XCTAssertEqual(list, [])
        XCTAssertThrowsError(try mock.expire(99))
    }

    func testUpdateProxyValuesChange422AboveSixtyOrUnsupportedCityRotation400WhenExpired() async throws {
        let (mock, client, proxy) = try await withProxy()
        let updated = try await client.client.updateProxy(proxy.id, rotateIpFreq: 5, rotateCityFreq: 2)
        XCTAssertEqual(updated.rotateIpFreq, 5)
        XCTAssertEqual(updated.rotateCityFreq, 2)
        let tooHigh = await caught { try await client.client.updateProxy(proxy.id, rotateIpFreq: 61) }
        XCTAssertEqual(tooHigh?.errors, ["rotate_ip_freq": ["The rotate ip freq must not be greater than 60."]])
        let shared = try await buyShared(client)
        let city = await caught { try await client.client.updateProxy(shared.id, rotateCityFreq: 8) }
        XCTAssertEqual(city?.kind, "validation")
        try mock.expire(proxy.id)
        let expired = await caught { try await client.client.updateProxy(proxy.id, rotateIpFreq: 0) }
        XCTAssertEqual(expired?.status, 400)
        XCTAssertEqual(expired?.message, "Proxy expired.")
    }

    func testRotateCity202AgainWithin180sIs429ThenAllowedAfterAdvanceClock() async throws {
        let (mock, client, proxy) = try await withProxy()
        try await client.client.rotateCity(proxy.id)
        mock.advanceClock(30)
        let error = await caught { try await client.client.rotateCity(proxy.id) }
        XCTAssertEqual(error?.kind, "rateLimit")
        XCTAssertEqual(error?.retryAfter, 150)
        XCTAssertEqual(error?.message, "Too many attempts. Try again in 150 seconds.")
        mock.advanceClock(150)
        try await client.client.rotateCity(proxy.id)
        let shared = try await buyShared(client)
        let unsupported = await caught { try await client.client.rotateCity(shared.id) }
        XCTAssertEqual(unsupported?.status, 400)
    }

    func testFingerprintProfilesSetResetUnknown422Shared400() async throws {
        let (_, client, proxy) = try await withProxy()
        var profiles = try await client.client.fingerprintProfiles(proxy.id)
        XCTAssertNil(profiles.current)
        XCTAssertTrue(profiles.profiles.contains("Linux"))
        try await client.client.setFingerprint(proxy.id, "Linux")
        profiles = try await client.client.fingerprintProfiles(proxy.id)
        XCTAssertEqual(profiles.current, "Linux")
        let unknown = await caught { try await client.client.setFingerprint(proxy.id, "BeOS") }
        XCTAssertEqual(unknown?.kind, "validation")
        XCTAssertEqual(unknown?.errors, ["fingerprint": ["Invalid fingerprint value."]])
        try await client.client.setFingerprint(proxy.id, nil)
        profiles = try await client.client.fingerprintProfiles(proxy.id)
        XCTAssertNil(profiles.current)
        let shared = try await buyShared(client)
        let sharedProfiles = await caught { try await client.client.fingerprintProfiles(shared.id) }
        XCTAssertEqual(sharedProfiles?.status, 400)
        XCTAssertEqual(sharedProfiles?.message, "Provider doesn't support fingerprint.")
        let sharedReset = await caught { try await client.client.setFingerprint(shared.id, nil) }
        XCTAssertEqual(sharedReset?.status, 400)
        let sharedSet = await caught { try await client.client.setFingerprint(shared.id, "Linux") }
        XCTAssertEqual(sharedSet?.status, 422)
    }

    func testRotateByToken202Then429Within120s400UnknownOrExpired422Missing() async throws {
        let (mock, client, proxy) = try await withProxy()
        let url = try XCTUnwrap(proxy.rotateIpUrl)
        try await client.client.rotate(url)
        XCTAssertNil(mock.requests.last?.headers["authorization"])
        mock.advanceClock(119)
        let cooldown = await caught { try await client.client.rotate(url) }
        XCTAssertEqual(cooldown?.kind, "rateLimit")
        XCTAssertEqual(cooldown?.retryAfter, 1)
        XCTAssertEqual(cooldown?.message, "Too many attempts. Try again in 1 seconds.")
        mock.advanceClock(1)
        try await client.client.rotate(url)
        let unknown = await caught { try await client.client.rotate(String(repeating: "u", count: 64)) }
        XCTAssertEqual(unknown?.status, 400)
        XCTAssertEqual(unknown?.message, "Proxy expired or doesn't exist.")
        let missing = await caught { try await client.client.rotate("") }
        XCTAssertEqual(missing?.status, 422)
        XCTAssertEqual(missing?.errors, ["token": ["The token field is required."]])
        try mock.expire(proxy.id)
        mock.advanceClock(200)
        let expired = await caught { try await client.client.rotate(url) }
        XCTAssertEqual(expired?.status, 400)
    }

    // MARK: - sale

    func testCatalogSharedThenPrivatePeriods1730NilWhenOutOfStock() async throws {
        let catalog = try await MockOnlineProxy().client().sale.catalog()
        let de = catalog[0]
        let shared = CatalogTypePrice(type: .shared, price: nil)
        XCTAssertEqual(de.country, "DE")
        XCTAssertEqual(de.types, [shared, CatalogTypePrice(type: .private, price: "2.50")])
        XCTAssertEqual(
            de.periods,
            [
                CatalogPeriod(period: 1, types: [shared, CatalogTypePrice(type: .private, price: "2.50")]),
                CatalogPeriod(period: 7, types: [shared, CatalogTypePrice(type: .private, price: "12.00")]),
                CatalogPeriod(period: 30, types: [shared, CatalogTypePrice(type: .private, price: "40.00")]),
            ])
        XCTAssertEqual(
            catalog[1].types,
            [CatalogTypePrice(type: .shared, price: "0.90"), CatalogTypePrice(type: .private, price: nil)])
    }

    func testPoolsOneItemPerPeriodCountryTypeAndPriceWithTheStock() async throws {
        let client = try MockOnlineProxy().client()
        var pools = try await client.sale.pools(ProxyFilter(geoCountry: ["DE"]), period: 7)
        XCTAssertEqual(
            pools, [Pool(filters: PoolFilters(geoCountry: "DE", type: .private), count: 5, price: "12.00", period: 7)])
        pools = try await client.sale.pools()
        XCTAssertEqual(pools.count, 6)
        pools = try await client.sale.pools(cityRotation: true)
        XCTAssertEqual(pools.count, 3)
    }

    func testOfferCharacteristics400WhenTheStockIsShort422ForABadCount() async throws {
        let client = try MockOnlineProxy().client()
        let offer = try await client.sale.offer(
            filters: OfferFilter(type: .private), period: 1, price: "2.50", count: 5)
        XCTAssertEqual(
            offer,
            Offer(
                geoCity: ["Berlin"], geoOperator: ["Vodafone"], rotate: OfferRotation(configurable: true, freq: nil),
                network: ["4g"], vpn: false, fingerprintSupported: true))
        let short = await caught {
            try await client.sale.offer(filters: OfferFilter(type: .private), period: 1, price: "2.50", count: 6)
        }
        XCTAssertEqual(short?.status, 400)
        let bad = await caught {
            try await client.sale.offer(filters: OfferFilter(type: .private), period: 1, price: "2.50", count: 11)
        }
        XCTAssertEqual(bad?.status, 422)
        XCTAssertNotNil(bad?.errors["count"])
    }

    func testOrderManyAtThePoolPrice400ForAnotherPriceOrLowFunds422ForAShowcaseProxy() async throws {
        let mock = try MockOnlineProxy(balance: "3.00")
        let client = mock.client()
        let order = try await client.sale.orderMany(filters: OrderFilter(geoCountry: ["DE"]), period: 1, price: "2.50")
        XCTAssertEqual(order.id, 1)
        XCTAssertEqual(order.price, "2.50")
        XCTAssertEqual(order.fee, "0.75")
        XCTAssertEqual(order.income, "1.75")
        XCTAssertEqual(order.ipVersion, .ipv4)
        XCTAssertEqual(order.geoRegion, "Land Berlin")
        XCTAssertNil(order.batchOrderId)
        XCTAssertEqual(mock.balance(), "0.50")
        let price = await caught { try await client.sale.orderMany(period: 1, price: "2.49") }
        XCTAssertEqual(price?.message, "No proxies available to order")
        let funds = await caught { try await client.sale.orderMany(period: 1, price: "2.50") }
        XCTAssertEqual(funds?.message, "Insufficient funds.")
        let showcase = await caught {
            try await client.sale.orderMany(period: 1, price: "2.50", proxyId: 1, referrerShopId: "x")
        }
        XCTAssertEqual(showcase?.status, 422)
        XCTAssertEqual(showcase?.errors, ["proxy_id": ["The proxy_id is invalid."]])
    }

    func testBatchOrderAllOrNothingCreatedOrdersCarryBatchOrderId() async throws {
        let mock = try MockOnlineProxy()
        let client = mock.client()
        let batch = try await client.sale.batchOrder(
            filters: OrderFilter(geoCountry: ["US"]), period: 1, price: "0.90", count: 3)
        XCTAssertEqual(batch.id, 1)
        XCTAssertEqual(batch.count, 3)
        XCTAssertEqual(batch.status, .new)
        XCTAssertEqual(batch.price, "0.90")
        XCTAssertEqual(batch.filters.geoCountry, ["US"])
        XCTAssertEqual(batch.filters.type, [])
        XCTAssertFalse(batch.filters.cityRotation)
        XCTAssertEqual(mock.orders().map(\.batchOrderId), [1, 1, 1])
        XCTAssertEqual(mock.balance(), "97.30")
        let error = await caught { try await client.sale.batchOrder(period: 1, price: "0.90", count: 3) }
        XCTAssertEqual(error?.status, 400)
        XCTAssertEqual(mock.orders().count, 3)
        let page = try await client.orders.list()
        XCTAssertEqual(page.data.map(\.batchOrderId), [1, 1, 1])
    }

    func testSubscribe201AnIdenticalOne200400WhileInStock429At25() async throws {
        let mock = try MockOnlineProxy()
        let client = mock.client()
        let stocked = await caught {
            try await client.sale.subscribe(filters: OrderFilter(geoCountry: ["DE"]), email: "me@example.com")
        }
        XCTAssertEqual(stocked?.status, 400)
        XCTAssertEqual(stocked?.message, "Proxy in stock")
        try mock.setStock("DE", .private, 0)
        let sub = try await client.sale.subscribe(
            filters: OrderFilter(geoCountry: ["DE"]), period: 7, email: "me@example.com")
        XCTAssertEqual(sub.email, "me@example.com")
        XCTAssertEqual(sub.period, 7)
        XCTAssertNil(sub.satisfiedAt)
        XCTAssertEqual(sub.filters.geoCountry, ["DE"])
        let same = try await client.sale.subscribe(
            filters: OrderFilter(geoCountry: ["DE"]), period: 7, email: "me@example.com")
        XCTAssertEqual(same, sub)
        for i in 1..<25 {
            _ = try await client.sale.subscribe(filters: OrderFilter(geoCountry: ["DE"]), email: "u\(i)@example.com")
        }
        let limit = await caught {
            try await client.sale.subscribe(filters: OrderFilter(geoCountry: ["DE"]), email: "last@example.com")
        }
        XCTAssertEqual(limit?.kind, "rateLimit")
        XCTAssertNil(limit?.retryAfter)
        let invalid = await caught { try await client.sale.subscribe(email: "not-an-email") }
        XCTAssertEqual(invalid?.kind, "validation")
    }

    func testDeferredOrdersCreateNoDebitListFilterByStatusAndRecent() async throws {
        let mock = try MockOnlineProxy(balance: "0.00")
        let client = mock.client()
        let deferred = try await client.sale.createDeferredOrder(
            filters: OrderFilter(geoCountry: ["DE"]), period: 1, price: "2.50")
        XCTAssertEqual(deferred.status, .new)
        XCTAssertEqual(deferred.price, "2.50")
        XCTAssertNil(deferred.orderId)
        XCTAssertEqual(deferred.filters.geoCountry, ["DE"])
        XCTAssertEqual(mock.balance(), "0.00")
        var list = try await client.sale.deferredOrders()
        XCTAssertEqual(list, [deferred])
        list = try await client.sale.deferredOrders(status: .success)
        XCTAssertEqual(list, [])
        mock.advanceClock(31 * 60)
        list = try await client.sale.deferredOrders(recent: true)
        XCTAssertEqual(list, [])
        let error = await caught { try await client.sale.createDeferredOrder(period: 1, price: "9.99") }
        XCTAssertEqual(error?.status, 400)
    }

    // MARK: - orders

    func testListNewestFirst15PerPageLinksAndMetaFromToFilter() async throws {
        let mock = try MockOnlineProxy(
            balance: "1000.00",
            offers: [
                MockOffer(
                    country: "DE", type: .private, operator: "O2", city: "Munich", protocol: [.http],
                    prices: [1: "1.00"], stock: 20)
            ])
        let client = mock.client()
        for _ in 0..<16 {
            _ = try await client.client.order(period: 1, price: "1.00")
            mock.advanceClock(60)
        }
        let first = try await client.orders.list()
        XCTAssertEqual(first.data.count, 15)
        XCTAssertEqual(first.data.first?.id, 16)
        XCTAssertEqual(first.meta.currentPage, 1)
        XCTAssertEqual(first.meta.lastPage, 2)
        XCTAssertEqual(first.meta.from, 1)
        XCTAssertEqual(first.meta.to, 15)
        XCTAssertEqual(first.meta.total, 16)
        XCTAssertEqual(first.meta.perPage, 15)
        XCTAssertEqual(first.links.next, "https://onlineproxy.io/api/v1/orders/buyer?page=2")
        let second = try await client.orders.list(page: 2)
        XCTAssertEqual(second.data.map(\.id), [1])
        let empty = try await client.orders.list(page: 3)
        XCTAssertNil(empty.meta.from)
        XCTAssertNil(empty.meta.to)
        let window = try await client.orders.list(from: "2026-01-01T00:01:00Z", to: "2026-01-01T00:02:00Z")
        XCTAssertEqual(window.data.map(\.id), [3, 2])
        let local = try await client.orders.list(from: "2026-01-01 03:01:00", to: "2026-01-01T03:02:00+03:00")
        XCTAssertEqual(local.data.map(\.id), [3, 2])
        let invalid = await caught { try await client.orders.list(from: "yesterday") }
        XCTAssertEqual(invalid?.errors, ["from": ["The from field must be a valid date."]])
    }

    func testUpdateRotationAndProlongPeriod422ForAnUnavailablePeriod400WhenExpired() async throws {
        let (mock, client, proxy) = try await withProxy()
        let order = try await client.orders.update(proxy.id, rotateIpFreq: 10, prolongPeriod: .days(7))
        XCTAssertEqual(order.rotateIpFreq, 10)
        XCTAssertEqual(order.prolongPeriod, 7)
        let off = try await client.orders.update(proxy.id, prolongPeriod: .off)
        XCTAssertNil(off.prolongPeriod)
        let unavailable = await caught { try await client.orders.update(proxy.id, prolongPeriod: .days(14)) }
        XCTAssertEqual(unavailable?.errors, ["prolong_period": ["The selected renewal period is not available."]])
        try mock.expire(proxy.id)
        let expired = await caught { try await client.orders.update(proxy.id) }
        XCTAssertEqual(expired?.status, 400)
        XCTAssertEqual(expired?.message, "Proxy expired.")
    }

    func testRotate202WithRotateIpAvailableIn429Within60sIpRotatedAtSet() async throws {
        let (mock, client, proxy) = try await withProxy()
        var rotation = try await client.orders.rotate(proxy.id)
        XCTAssertEqual(rotation.rotateIpAvailableIn, 60)
        mock.advanceClock(59)
        let error = await caught { try await client.orders.rotate(proxy.id) }
        XCTAssertEqual(error?.kind, "rateLimit")
        XCTAssertEqual(error?.retryAfter, 1)
        mock.advanceClock(1)
        rotation = try await client.orders.rotate(proxy.id)
        XCTAssertEqual(rotation.rotateIpAvailableIn, 60)
        let listed = try await client.orders.list().data.first
        XCTAssertEqual(listed?.ipRotatedAt, "2026-01-01T00:01:00.000000Z")
    }

    func testCredentialsExternalIpAndVpnConfig400OnceExpired() async throws {
        let (mock, client, proxy) = try await withProxy()
        let credentials = try await client.orders.credentials(proxy.id)
        XCTAssertEqual(
            credentials,
            Credentials(protocol: .http, host: "proxy1.mock.invalid", port: 10001, login: "user1", password: "pass1"))
        let ip = try await client.orders.externalIp(proxy.id)
        XCTAssertEqual(ip.ip, "192.0.2.1")
        let vpn = try await client.orders.vpnConfig(proxy.id)
        XCTAssertEqual(vpn.contentType, "text/plain")
        XCTAssertEqual(vpn.filename, "config.ovpn")
        XCTAssertTrue(String(decoding: vpn.bytes, as: UTF8.self).contains("remote proxy1.mock.invalid"))
        try mock.expire(proxy.id)
        let errors = [
            await caught { try await client.orders.credentials(proxy.id) },
            await caught { try await client.orders.externalIp(proxy.id) },
            await caught { try await client.orders.vpnConfig(proxy.id) },
        ]
        for error in errors {
            XCTAssertEqual(error?.status, 400)
            XCTAssertEqual(error?.message, "Order is not on sale")
        }
        let unknown = await caught { try await client.orders.vpnConfig(99) }
        XCTAssertEqual(unknown?.kind, "notFound")
    }

    func testChangeProtocol201WithChanges422ForTheSameProtocol400AfterTwoChanges() async throws {
        let (_, client, proxy) = try await withProxy()
        let change = try await client.orders.changeProtocol(proxy.id, .socks5)
        XCTAssertEqual(change.orderId, proxy.id)
        XCTAssertEqual(change.changes.protocol, Change(from: .http, to: .socks5))
        XCTAssertEqual(change.changes.port, Change(from: 10001, to: 20001))
        let credentials = try await client.orders.credentials(proxy.id)
        XCTAssertEqual(credentials.protocol, .socks5)
        XCTAssertEqual(credentials.port, 20001)
        let same = await caught { try await client.orders.changeProtocol(proxy.id, .socks5) }
        XCTAssertEqual(same?.kind, "validation")
        _ = try await client.orders.changeProtocol(proxy.id, .http)
        let third = await caught { try await client.orders.changeProtocol(proxy.id, .socks5) }
        XCTAssertEqual(third?.status, 400)
        XCTAssertEqual(third?.message, "Protocol change is not available.")
    }

    func testRecoverAndRecoverySuccessAtOnce400ForASharedProxy404UnknownRecovery() async throws {
        let (_, client, proxy) = try await withProxy()
        let recovery = try await client.orders.recover(proxy.id, replaceAllowed: true)
        XCTAssertEqual(recovery.orderId, proxy.id)
        XCTAssertTrue(recovery.replaceAllowed)
        XCTAssertEqual(recovery.status, .success)
        XCTAssertEqual(recovery.availableIn, 0)
        let again = try await client.orders.recovery(recovery.id)
        XCTAssertEqual(again, recovery)
        let unknown = await caught { try await client.orders.recovery(999) }
        XCTAssertEqual(unknown?.kind, "notFound")
        XCTAssertEqual(unknown?.message, "ProxyRecovery not found.")
        let shared = try await buyShared(client)
        let unsupported = await caught { try await client.orders.recover(shared.id, replaceAllowed: false) }
        XCTAssertEqual(unsupported?.status, 400)
        XCTAssertEqual(unsupported?.message, "Recovery is not supported.")
    }

    func testFeedback201FirstThenAnUpdateKeepsOmittedFields422ForAShortReview() async throws {
        let (mock, client, proxy) = try await withProxy()
        let created = try await client.orders.feedback(proxy.id, rating: true)
        XCTAssertEqual(created.orderId, proxy.id)
        XCTAssertEqual(created.rating, true)
        XCTAssertNil(created.review)
        let updated = try await client.orders.feedback(proxy.id, review: "Works fine")
        XCTAssertEqual(updated.id, created.id)
        XCTAssertEqual(updated.rating, true)
        XCTAssertEqual(updated.review, "Works fine")
        let response = try await raw(mock, "POST", "v1/orders/\(proxy.id)/feedback", body: ["rating": false])
        XCTAssertEqual(response.status, 200)
        let short = await caught { try await client.orders.feedback(proxy.id, review: "no") }
        XCTAssertEqual(short?.status, 422)
    }

    // MARK: - account

    func testPaymentNumbersCheckBalancePeriodsFee() async throws {
        let (_, client, _) = try await withProxy()
        let payment = try await client.account.payment()
        XCTAssertEqual(payment.payment?.balance, Decimal(string: "97.5"))
        XCTAssertEqual(payment.payment?.spent, Decimal(string: "2.5"))
        XCTAssertNil(payment.bonus)
        let short = try await client.account.checkBalance(price: "40.00", count: 3)
        XCTAssertEqual(
            short,
            BalanceCheck(
                enough: false, lack: "22.50", bonusUsage: "0.00", bonusLeft: "0.00", bonusCredit: "0.00",
                balanceUsage: "97.50", balanceLeft: "0.00"))
        let enough = try await client.account.checkBalance(price: "1.00", count: 2)
        XCTAssertTrue(enough.enough)
        XCTAssertEqual(enough.balanceUsage, "2.00")
        XCTAssertEqual(enough.balanceLeft, "95.50")
        let invalid = await caught { try await client.account.checkBalance(price: "1.00", count: 11) }
        XCTAssertEqual(invalid?.kind, "validation")
        let periods = try await client.account.periods()
        XCTAssertEqual(periods, [1, 7, 14, 30])
        let fee = try await client.account.fee()
        XCTAssertEqual(fee, Fee(percent: 30, min: "0.30"))
    }

    // MARK: - control API

    func testFailNextDefaultBodiesAPathFilter429RetryAfter60456BillingQuirk() async throws {
        let mock = try MockOnlineProxy()
        let client = mock.client()
        mock.failNext(401)
        var error = await caught { try await client.client.balance() }
        XCTAssertEqual(error?.kind, "auth")
        XCTAssertEqual(error?.message, "Unauthenticated.")
        mock.failNext(404)
        error = await caught { try await client.client.balance() }
        XCTAssertEqual(error?.kind, "notFound")
        mock.failNext(422, ["message": "Bad.", "errors": ["period": ["Bad."]]])
        error = await caught { try await client.client.balance() }
        XCTAssertEqual(error?.kind, "validation")
        XCTAssertEqual(error?.errors, ["period": ["Bad."]])
        mock.failNext(429)
        error = await caught { try await client.client.balance() }
        XCTAssertEqual(error?.kind, "rateLimit")
        XCTAssertEqual(error?.retryAfter, 60)
        XCTAssertEqual(error?.message, "Too Many Attempts.")
        mock.failNext(456)
        error = await caught { try await client.client.balance() }
        XCTAssertEqual(error?.kind, "banned")
        mock.failNext(400, ["message": "Nope"])
        error = await caught { try await client.client.balance() }
        XCTAssertEqual(error?.status, 400)
        XCTAssertEqual(error?.message, "Nope")

        mock.failNext(200, ["error": "WARNING_LOW_BALANCE"], path: "v1/sale/order")
        let balance = try await client.client.balance()
        XCTAssertEqual(balance.balance, "100.00")
        let billing = await caught { try await client.sale.orderMany(period: 1, price: "2.50") }
        XCTAssertEqual(
            billing, .api(APIError(status: 200, message: "WARNING_LOW_BALANCE", body: ["error": "WARNING_LOW_BALANCE"]))
        )
        XCTAssertEqual(mock.orders(), [])
    }

    func testFailNextTransportANonJSONBodyOnce() async throws {
        let mock = try MockOnlineProxy()
        let client = mock.client()
        mock.failNextTransport()
        var error = await caught { try await client.client.balance() }
        XCTAssertEqual(error?.kind, "transport")
        XCTAssertEqual(error?.status, 502)
        mock.failNextTransport(status: 503, path: "v1/config/fee")
        _ = try await client.client.balance()
        error = await caught { try await client.account.fee() }
        XCTAssertEqual(error?.kind, "transport")
        XCTAssertEqual(error?.status, 503)
        _ = try await client.account.fee()
    }

    func testSetBalanceBalanceAddOfferSetStockThrowsForAnUnknownOfferOptionsValidated() async throws {
        let mock = try MockOnlineProxy()
        try mock.setBalance("0.50")
        XCTAssertEqual(mock.balance(), "0.50")
        XCTAssertThrowsError(try mock.setBalance("1.234"))
        XCTAssertThrowsError(try mock.setStock("FR", .private, 1))
        XCTAssertThrowsError(try MockOnlineProxy(balance: "x"))
        mock.addOffer(
            MockOffer(
                country: "FR", type: .shared, operator: "Orange", city: "Paris", protocol: [.http],
                prices: [14: "0.40"], stock: 1))
        let tariffs = try await mock.client().client.tariffs(ProxyFilter(geoCountry: ["FR"]))
        XCTAssertEqual(tariffs, [Tariff(period: 14, price: "0.40")])
    }

    func testClockOptionSetsTheStartResetRestoresBalanceOffersClockAndClearsOrdersAndLogs() async throws {
        let mock = try MockOnlineProxy(clock: Date(timeIntervalSince1970: 1_903_867_200))  // 2030-05-01T12:00:00Z
        let client = mock.client()
        let proxy = try await client.client.order(filters: OrderFilter(geoCountry: ["DE"]), period: 7, price: "12.00")
        XCTAssertEqual(proxy.startAt, "2030-05-01T12:00:00.000000Z")
        XCTAssertEqual(proxy.stopAt, "2030-05-08T12:00:00.000000Z")
        try mock.setStock("DE", .private, 0)
        mock.advanceClock(100)
        mock.failNext(500)
        mock.reset()
        XCTAssertEqual(mock.orders(), [])
        XCTAssertEqual(mock.requests, [])
        XCTAssertEqual(mock.balance(), "100.00")
        let balance = try await client.client.balance()
        XCTAssertEqual(balance.balance, "100.00")
        let again = try await client.client.order(filters: OrderFilter(geoCountry: ["DE"]), period: 7, price: "12.00")
        XCTAssertEqual(again.id, 1)
        XCTAssertEqual(again.startAt, "2030-05-01T12:00:00.000000Z")
    }

    func testOrdersReturnsCopies() async throws {
        let (mock, _, proxy) = try await withProxy()
        var copy = try XCTUnwrap(mock.orders().first)
        copy.stopAt = 0
        XCTAssertGreaterThan(mock.orders()[0].stopAt, 0)
        XCTAssertEqual(copy.id, proxy.id)
    }

    func testConcurrentRequestsAreSerializedByTheOwner() async throws {
        let mock = try MockOnlineProxy(
            balance: "1000.00",
            offers: [
                MockOffer(
                    country: "DE", type: .private, operator: "O2", city: "Munich", protocol: [.http],
                    prices: [1: "1.00"], stock: 50)
            ])
        let client = mock.client()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<50 {
                group.addTask { _ = try await client.client.order(period: 1, price: "1.00") }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(Set(mock.orders().map(\.id)), Set(1...50))
        XCTAssertEqual(mock.balance(), "950.00")
    }

    func testMoneyAndTimeHelpers() {
        XCTAssertEqual(toCents("2.5"), 250)
        XCTAssertEqual(toCents("-0.05"), -5)
        XCTAssertNil(toCents("1.234"))
        XCTAssertNil(toCents(".5"))
        XCTAssertNil(toCents("1e3"))
        XCTAssertEqual(fromCents(-5), "-0.05")
        XCTAssertEqual(iso(mockEpoch), "2026-01-01T00:00:00.000000Z")
        XCTAssertEqual(parseTime("2026-01-01"), mockEpoch - 3 * 3600)
        XCTAssertEqual(parseTime("2026-01-01T00:00:00.123Z"), mockEpoch)
        XCTAssertEqual(parseTime("2026-01-01T05:30:00+0530"), mockEpoch)
        XCTAssertNil(parseTime("2026-13-01"))
        XCTAssertNil(parseTime("2026-01-01T25:00"))
    }
}
