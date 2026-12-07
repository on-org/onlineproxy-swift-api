/// `client.sale` through a fake transport with the captures as answers.
import Foundation
import XCTest

@testable import OnlineProxy

final class SaleTests: XCTestCase {
    private let saleFilters: JSONValue = [
        "geo_country": ["DE"], "geo_region": [], "geo_city": [], "geo_operator": [], "type": ["private"],
        "protocol": [], "city_rotation": false,
    ]

    private func order() throws -> JSONValue {
        try XCTUnwrap(try fixture("put_api_v1_orders_order_flow_200")["data"])
    }

    func testCatalogWithoutABearerTokenNoDataWrapper() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_v1_sale_catalog_anon_200")])
        let catalog = try await client.sale.catalog()
        XCTAssertEqual(catalog, try model([CatalogItem].self, "get_api_v1_sale_catalog_anon_200"))
        XCTAssertEqual(catalog[0].country, "UA")
        XCTAssertEqual(
            catalog[0].types, [CatalogTypePrice(type: .shared, price: "0.54"), .init(type: .private, price: "1.80")])
        XCTAssertEqual(catalog[0].periods.map(\.period), [1, 7, 30])
        let call = try await transport.last()
        XCTAssertEqual(call.path, "v1/sale/catalog")
        XCTAssertNil(call.headers["Authorization"])
    }

    func testCountriesWithoutATokenUnwrapped() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_v1_sale_countries_anon_200")])
        let countries = try await client.sale.countries()
        XCTAssertEqual(countries, ["AD", "AE", "AF"])
        let call = try await transport.last()
        XCTAssertEqual(call.path, "v1/sale/countries")
        XCTAssertNil(call.headers["Authorization"])
    }

    func testPoolsWithFiltersPeriodAndCityRotation() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_v1_sale_pools_200")])
        let pools = try await client.sale.pools(ProxyFilter(type: [.shared, .private]), period: 1, cityRotation: true)
        XCTAssertEqual(
            pools[2], Pool(filters: PoolFilters(geoCountry: "US", type: .private), count: 2, price: "4.00", period: 1))
        let call = try await transport.last()
        XCTAssertEqual(call.headers["Authorization"], "Bearer test-key")
        XCTAssertEqual(call.query, ["type[]=shared", "type[]=private", "period=1", "city_rotation=1"])
    }

    func testOfferFiltersNestedTypeSingle() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_v1_sale_offer_200")])
        let offer = try await client.sale.offer(
            filters: OfferFilter(type: .shared, geoCity: ["Kyiv"]), period: 7, price: "3.25", count: 1)
        XCTAssertEqual(
            offer,
            Offer(
                geoCity: ["Kyiv"], geoOperator: ["Kyivstar"], rotate: OfferRotation(configurable: false, freq: [3]),
                network: ["3g", "4g", "5g"], vpn: false, fingerprintSupported: false))
        let call = try await transport.last()
        XCTAssertEqual(call.path, "v1/sale/offer")
        XCTAssertEqual(
            call.query, ["filters[geo_city][]=Kyiv", "filters[type]=shared", "period=7", "price=3.25", "count=1"])
    }

    func testOrderManyPostsAndUnwrapsTheOrder() async throws {
        let data = try order()
        let (client, transport) = fakeClient([
            .json(["data": data], status: 201), .json(["data": data], status: 201),
        ])
        let order = try await client.sale.orderMany(filters: OrderFilter(geoCountry: ["DE"]), period: 1, price: "2.50")
        XCTAssertEqual(order, try Requester.decoder().decode(Order.self, from: JSONEncoder().encode(data)))
        XCTAssertEqual(order.id, 3122)
        _ = try await client.sale.orderMany(
            filters: OrderFilter(type: [.private]), period: 7, price: "1.00", proxyId: 9, referrerShopId: "shop1")
        let calls = await transport.calls
        XCTAssertEqual(calls[0].method, "POST")
        XCTAssertEqual(calls[0].path, "v1/sale/order")
        XCTAssertEqual(calls[0].json, ["filters": ["geo_country": ["DE"]], "period": 1, "price": "2.50"])
        XCTAssertEqual(
            calls[1].json,
            [
                "filters": ["type": ["private"]], "period": 7, "price": "1.00", "proxy_id": 9,
                "referrer_shop_id": "shop1",
            ])
    }

    func testBatchOrder() async throws {
        let batch: JSONValue = [
            "id": 4, "user_id": 1, "filters": saleFilters, "period": 7, "price": "12.00", "count": 3,
            "status": "new", "created_at": "x", "updated_at": "x",
        ]
        let (client, transport) = fakeClient([.json(["data": batch], status: 201)])
        let result = try await client.sale.batchOrder(
            filters: OrderFilter(geoCountry: ["DE"]), period: 7, price: "12.00", count: 3)
        XCTAssertEqual(result.id, 4)
        XCTAssertEqual(result.status, .new)
        XCTAssertEqual(result.filters.type, [.private])
        XCTAssertFalse(result.filters.cityRotation)
        let call = try await transport.last()
        XCTAssertEqual(call.path, "v1/sale/batchOrder")
        XCTAssertEqual(call.json, ["filters": ["geo_country": ["DE"]], "period": 7, "price": "12.00", "count": 3])
    }

    func testSubscribe() async throws {
        let sub: JSONValue = [
            "id": 2, "user_id": 1, "email": "me@example.com", "filters": saleFilters, "period": nil,
            "check_at": nil, "satisfied_at": nil, "created_at": "x", "updated_at": "x",
        ]
        let (client, transport) = fakeClient([.json(["data": sub], status: 201)])
        let result = try await client.sale.subscribe(filters: OrderFilter(geoCountry: ["DE"]), email: "me@example.com")
        XCTAssertEqual(result.email, "me@example.com")
        XCTAssertNil(result.period)
        let call = try await transport.last()
        XCTAssertEqual(call.path, "v1/sale/order/subscriptions")
        XCTAssertEqual(call.json, ["filters": ["geo_country": ["DE"]], "email": "me@example.com"])
    }

    func testDeferredOrdersWithStatusAndRecent() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_v1_deferred-orders_200"), .json(["data": []])])
        let first = try await client.sale.deferredOrders()
        XCTAssertEqual(first, [])
        _ = try await client.sale.deferredOrders(status: .pending, recent: true)
        let calls = await transport.calls
        XCTAssertEqual(calls[0].path, "v1/deferred-orders")
        XCTAssertEqual(calls.map(\.query), [[], ["status=pending", "recent=1"]])
    }

    func testCreateDeferredOrder() async throws {
        let deferred: JSONValue = [
            "id": 3, "user_id": 1, "payment_order_id": nil, "shop_user_id": nil, "proxy_id": nil,
            "filters": saleFilters, "period": 1, "price": "2.50", "test_allow_real": false, "status": "new",
            "order_id": nil, "created_at": "x", "updated_at": "x",
        ]
        let (client, transport) = fakeClient([.json(["data": deferred], status: 201)])
        let result = try await client.sale.createDeferredOrder(period: 1, price: "2.50")
        XCTAssertEqual(result.id, 3)
        XCTAssertEqual(result.status, .new)
        XCTAssertEqual(result.price, "2.50")
        let call = try await transport.last()
        XCTAssertEqual(call.method, "POST")
        XCTAssertEqual(call.path, "v1/deferred-orders")
        XCTAssertEqual(call.json, ["period": 1, "price": "2.50"])
    }
}
