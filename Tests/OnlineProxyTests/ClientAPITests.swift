/// `client.client` (Client API) through a fake transport with the captures as answers.
import Foundation
import XCTest

@testable import OnlineProxy

final class ClientAPITests: XCTestCase {
    private let proxyFixture = "get_api_client_v1_proxies_order_flow_200"

    func testBalanceMoneyStaysAString() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_client_v1_balance_200")])
        let balance = try await client.client.balance()
        XCTAssertEqual(balance, Balance(balance: "97.50"))
        let call = try await transport.last()
        XCTAssertEqual(call.method, "GET")
        XCTAssertEqual(call.path, "client/v1/balance")
    }

    func testFiltersListsSentAsObjectsWithNumericKeysBecomeArraysInOrder() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_client_v1_filters_200")])
        let filters = try await client.client.filters(ProxyFilter(geoCountry: ["US", "DE"], type: [.private]))
        let call = try await transport.last()
        XCTAssertEqual(call.path, "client/v1/filters")
        XCTAssertEqual(call.query, ["geo_country[]=US", "geo_country[]=DE", "type[]=private"])
        XCTAssertEqual(
            filters,
            AvailableFilters(
                geoCountry: ["US", "DE", "GB"], geoRegion: ["New York", "Land Berlin", "England"],
                geoCity: [
                    FilterCity(geoCity: "New York", geoCountry: "US"), FilterCity(geoCity: "Berlin", geoCountry: "DE"),
                    FilterCity(geoCity: "London", geoCountry: "GB"),
                ],
                geoOperator: [
                    FilterOperator(geoOperator: "Verizon", geoCountry: "US"),
                    FilterOperator(geoOperator: "Telekom", geoCountry: "DE"),
                    FilterOperator(geoOperator: "EE", geoCountry: "GB"),
                ],
                type: [.private, .shared], protocol: [.http, .socks5]))
    }

    func testFiltersPlainArraysAndNullItemsStayAsTheyAre() async throws {
        let (client, transport) = fakeClient([
            .json([
                "geo_country": ["RU", nil], "geo_region": [], "geo_city": [], "geo_operator": [], "type": ["shared"],
                "protocol": ["http"],
            ])
        ])
        let filters = try await client.client.filters()
        XCTAssertEqual(
            filters,
            AvailableFilters(
                geoCountry: ["RU", nil], geoRegion: [], geoCity: [], geoOperator: [], type: [.shared],
                protocol: [.http]))
        let call = try await transport.last()
        XCTAssertEqual(call.query, [])
    }

    func testTariffsWithFilters() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_client_v1_tariffs_200")])
        let tariffs = try await client.client.tariffs(ProxyFilter(geoCountry: ["UA"], protocol: [.http, .socks5]))
        XCTAssertEqual(tariffs[1], Tariff(period: 7, price: "3.25"))
        let call = try await transport.last()
        XCTAssertEqual(call.query, ["geo_country[]=UA", "protocol[]=http", "protocol[]=socks5"])
    }

    func testOrderPostsAJSONBodyEmptyFiltersOmitted() async throws {
        let (client, transport) = fakeClient([
            .fixture(proxyFixture, status: 201), .fixture(proxyFixture, status: 201),
        ])
        let proxy = try await client.client.order(
            filters: OrderFilter(geoCountry: ["DE"], geoCity: [], type: [.private], cityRotation: false), period: 1,
            price: "2.50")
        XCTAssertEqual(proxy, try model(Proxy.self, proxyFixture))
        XCTAssertEqual(proxy.id, 3122)
        XCTAssertEqual(proxy.protocol, .socks5)
        XCTAssertTrue(proxy.private)
        XCTAssertNil(proxy.rotateIpFreqOptions)
        XCTAssertEqual(proxy.startAt, "2026-12-07T11:59:44.000000Z")
        _ = try await client.client.order(period: 7, price: "12.00")
        let calls = await transport.calls
        XCTAssertEqual(calls[0].method, "POST")
        XCTAssertEqual(calls[0].path, "client/v1/order")
        XCTAssertEqual(calls[0].headers["Content-Type"], "application/json")
        XCTAssertEqual(
            calls[0].json,
            [
                "filters": ["geo_country": ["DE"], "type": ["private"], "city_rotation": false], "period": 1,
                "price": "2.50",
            ])
        XCTAssertEqual(calls[1].json, ["period": 7, "price": "12.00"])
    }

    func testProxiesExpiredAsOneZeroOmittedWhenUnset() async throws {
        let (client, transport) = fakeClient([
            .fixture("get_api_client_v1_proxies_flow_200"), .fixture("get_api_client_v1_proxies_200"), .json([]),
        ])
        let list = try await client.client.proxies()
        XCTAssertEqual(list.first?.id, 3122)
        XCTAssertEqual(list.first?.private, true)
        let expired = try await client.client.proxies(expired: true)
        XCTAssertEqual(expired, [])
        _ = try await client.client.proxies(expired: false)
        let calls = await transport.calls
        XCTAssertEqual(calls.map(\.query), [[], ["expired=1"], ["expired=0"]])
    }

    func testProxyGetsOneUnknownIsNotFound() async throws {
        let (client, transport) = fakeClient([
            .fixture(proxyFixture), .fixture("get_api_client_v1_proxies_order_404", status: 404),
        ])
        let proxy = try await client.client.proxy(3122)
        XCTAssertEqual(proxy, try model(Proxy.self, proxyFixture))
        let error = await caught { try await client.client.proxy(1) }
        XCTAssertEqual(error?.kind, "notFound")
        XCTAssertEqual(error?.message, "Order not found.")
        let calls = await transport.calls
        XCTAssertEqual(calls[0].path, "client/v1/proxies/3122")
    }

    func testUpdateProxyPutsAndA422CarriesErrors() async throws {
        let (client, transport) = fakeClient([
            .fixture("put_api_client_v1_proxies_order_flow_200"),
            .fixture("put_api_client_v1_proxies_order_flow_422", status: 422),
        ])
        let proxy = try await client.client.updateProxy(3122, rotateIpFreq: 0, rotateCityFreq: 2)
        XCTAssertEqual(proxy.id, 3122)
        let error = await caught { try await client.client.updateProxy(3122, rotateIpFreq: 61) }
        XCTAssertEqual(error?.kind, "validation")
        XCTAssertEqual(error?.errors, ["rotate_ip_freq": ["The rotate ip freq must not be greater than 60."]])
        let calls = await transport.calls
        XCTAssertEqual(calls[0].method, "PUT")
        XCTAssertEqual(calls[0].json, ["rotate_ip_freq": 0, "rotate_city_freq": 2])
        XCTAssertEqual(calls[1].json, ["rotate_ip_freq": 61])
    }

    func testRotateCityPostsWithoutABody() async throws {
        let (client, transport) = fakeClient([
            .json(["message": "Proxy server within the city will be changed soon."], status: 202)
        ])
        try await client.client.rotateCity(3122)
        let call = try await transport.last()
        XCTAssertEqual(call.method, "POST")
        XCTAssertEqual(call.path, "client/v1/proxies/3122/rotate-city")
        XCTAssertNil(call.body)
    }

    func testFingerprintProfilesASharedProxyIs400() async throws {
        let (client, transport) = fakeClient([
            .json(["profiles": ["Windows 7", "Linux"], "current": nil]),
            .fixture("get_api_client_v1_proxies_order_fingerprint-profiles_flow_400", status: 400),
        ])
        let profiles = try await client.client.fingerprintProfiles(5)
        XCTAssertEqual(profiles, FingerprintProfiles(profiles: ["Windows 7", "Linux"], current: nil))
        let error = await caught { try await client.client.fingerprintProfiles(5) }
        XCTAssertEqual(error?.status, 400)
        XCTAssertEqual(error?.message, "Provider doesn't support fingerprint.")
        let calls = await transport.calls
        XCTAssertEqual(calls[0].path, "client/v1/proxies/5/fingerprint-profiles")
    }

    func testSetFingerprintPutsTheValueOrNull() async throws {
        let (client, transport) = fakeClient([.empty(status: 204), .empty(status: 204)])
        try await client.client.setFingerprint(5, "Linux")
        try await client.client.setFingerprint(5, nil)
        let calls = await transport.calls
        XCTAssertEqual(calls.map(\.method), ["PUT", "PUT"])
        XCTAssertEqual(calls.map(\.path), ["client/v1/proxies/5/fingerprint", "client/v1/proxies/5/fingerprint"])
        XCTAssertEqual(calls.map(\.json), [["fingerprint": "Linux"], ["fingerprint": nil]])
    }

    func testRotateByTokenWithoutBearerAcceptsTheRotateURL() async throws {
        let token = String(repeating: "x", count: 64)
        let (client, transport) = fakeClient([
            .fixture("get_api_client_v1_rotate_flow_202", status: 202),
            .fixture("get_api_client_v1_rotate_flow_202", status: 202),
            .fixture("get_api_client_v1_rotate_anon_422", status: 422),
        ])
        try await client.client.rotate(token)
        let url = try XCTUnwrap(try model(Proxy.self, proxyFixture).rotateIpUrl)
        try await client.client.rotate(url)
        let error = await caught { try await client.client.rotate("") }
        XCTAssertEqual(error?.kind, "validation")
        XCTAssertEqual(error?.status, 422)
        let calls = await transport.calls
        for call in calls.prefix(2) {
            XCTAssertEqual(call.method, "GET")
            XCTAssertEqual(call.path, "client/v1/rotate")
            XCTAssertEqual(call.query, ["token=\(token)"])
            XCTAssertNil(call.headers["Authorization"])
        }
        XCTAssertEqual(calls[2].query, [])
    }
}
