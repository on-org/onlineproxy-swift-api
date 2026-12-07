import Foundation
import XCTest

@testable import OnlineProxy

final class ClientTests: XCTestCase {
    // MARK: - options and encoding

    func testVersionMatchesTheChangelog() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let changelog = try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        let latest = changelog.split(separator: "\n").first { $0.hasPrefix("## ") }
        XCTAssertEqual(latest, "## \(OnlineProxyClient.version)")
    }

    func testSendsTokenAsBearerAcceptAndUserAgentNoLangUnlessSet() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_client_v1_balance_200")])
        _ = try await client.client.balance()
        let call = try await transport.last()
        XCTAssertEqual(call.headers["Authorization"], "Bearer test-key")
        XCTAssertEqual(call.headers["Accept"], "application/json")
        XCTAssertEqual(call.headers["User-Agent"], "onlineproxy-swift-api/\(OnlineProxyClient.version)")
        XCTAssertNil(call.headers["Content-Type"])
        XCTAssertEqual(call.query, [])
        XCTAssertEqual(call.timeout, 30)
    }

    func testAppliesLangAndBaseURLWithoutTrailingSlash() async throws {
        let (client, transport) = fakeClient(
            [.json(["balance": "1.00"])], baseURL: "https://api.test/api", lang: "ru")
        _ = try await client.client.balance()
        let call = try await transport.last()
        XCTAssertEqual(call.url.absoluteString, "https://api.test/api/client/v1/balance?lang=ru")
        XCTAssertEqual(call.query, ["lang=ru"])
    }

    func testNoAuthorizationHeaderWithoutToken() async throws {
        for key in [nil, ""] as [String?] {
            let (client, transport) = fakeClient([.json(["balance": "1.00"])], apiKey: key)
            _ = try await client.client.balance()
            let call = try await transport.last()
            XCTAssertNil(call.headers["Authorization"])
        }
    }

    func testDefaultBaseURL() async throws {
        let transport = FakeTransport([.json(["balance": "1.00"])])
        _ = try await OnlineProxyClient(apiKey: "k", transport: transport).client.balance()
        let call = try await transport.last()
        XCTAssertEqual(call.url.absoluteString, "https://onlineproxy.io/api/client/v1/balance")
    }

    func testEncodesListsWithBracketsBooleansAsOneZeroAndNestedFiltersOmitsEmptyValues() async throws {
        let (client, transport) = fakeClient([.json(["data": []]), .fixture("get_api_v1_sale_offer_200")])
        _ = try await client.sale.pools(
            ProxyFilter(geoCountry: ["US", "DE"], type: [], protocol: [.http]), cityRotation: false)
        _ = try await client.sale.offer(
            filters: OfferFilter(type: .shared, geoCountry: ["US"], cityRotation: true), period: 7, price: "1.50",
            count: 3)
        let calls = await transport.calls
        XCTAssertEqual(calls[0].query, ["geo_country[]=US", "geo_country[]=DE", "protocol[]=http", "city_rotation=0"])
        XCTAssertEqual(
            calls[1].query,
            [
                "filters[geo_country][]=US", "filters[city_rotation]=1", "filters[type]=shared", "period=7",
                "price=1.50", "count=3",
            ])
    }

    func testPlusInQueryValuesIsEncoded() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_v1_orders_buyer_200")])
        _ = try await client.orders.list(from: "2026-12-01T00:00:00+03:00")
        let call = try await transport.last()
        XCTAssertTrue(call.url.absoluteString.contains("from=2026-12-01T00:00:00%2B03:00"), call.url.absoluteString)
        XCTAssertEqual(call.query, ["from=2026-12-01T00:00:00+03:00"])
    }

    func testRejectsANonPositivePathIDBeforeSending() async throws {
        let (client, transport) = fakeClient([])
        let first = await caught { try await client.client.proxy(0) }
        XCTAssertEqual(first, .invalidArgument(message: "Expected a positive integer id, got 0"))
        let second = await caught { try await client.orders.rotate(-1) }
        XCTAssertEqual(second?.kind, "invalidArgument")
        let calls = await transport.calls
        XCTAssertEqual(calls, [])
    }

    // MARK: - response handling

    func test401IsAuthErrorWithTheServerMessage() async throws {
        let (client, _) = fakeClient([.fixture("get_api_client_v1_balance_anon_401", status: 401)])
        let error = await caught { try await client.client.balance() }
        XCTAssertEqual(
            error,
            .auth(APIError(status: 401, message: "Unauthenticated.", body: ["message": "Unauthenticated."])))
        XCTAssertEqual(error?.status, 401)
        XCTAssertEqual(error?.errors, [:])
    }

    func test403IsAuthError() async throws {
        let (client, _) = fakeClient([.json(["message": "This action is unauthorized."], status: 403)])
        let error = await caught { try await client.client.proxy(1) }
        XCTAssertEqual(error?.kind, "auth")
        XCTAssertEqual(error?.status, 403)
    }

    func test404IsNotFound() async throws {
        let (client, _) = fakeClient([.fixture("get_api_v1_proxy-recoveries_proxy_recovery_404", status: 404)])
        let error = await caught { try await client.orders.recovery(9) }
        XCTAssertEqual(error?.kind, "notFound")
        XCTAssertEqual(error?.message, "ProxyRecovery not found.")
    }

    func test422IsValidationWithErrors() async throws {
        let (client, _) = fakeClient([.fixture("get_api_v1_sale_offer_422", status: 422)])
        let error = await caught {
            try await client.sale.offer(filters: OfferFilter(type: .shared), period: 1, price: "1.00", count: 1)
        }
        XCTAssertEqual(error?.kind, "validation")
        XCTAssertEqual(error?.errors["filters.type"], ["The filters.type field is required."])
        let body = try fixture("get_api_v1_sale_offer_422")
        XCTAssertEqual(error?.details?.body, body)
    }

    func test429IsRateLimitWithRetryAfterFromTheHeaderNilWithoutIt() async throws {
        let (client, _) = fakeClient([
            .fixture("post_api_client_v1_rotate_flow_429", status: 429, headers: ["retry-after": "120"]),
            .json(["message": "The limit of 25 active subscriptions has been reached"], status: 429),
        ])
        let first = await caught { try await client.client.rotate(String(repeating: "t", count: 64)) }
        XCTAssertEqual(first?.kind, "rateLimit")
        XCTAssertEqual(first?.retryAfter, 120)
        XCTAssertEqual(first?.message, "Too many attempts. Try again in 120 seconds.")
        let second = await caught { try await client.sale.subscribe(email: "a@b.c") }
        XCTAssertEqual(second?.status, 429)
        XCTAssertEqual(second?.kind, "rateLimit")
        XCTAssertNil(second?.retryAfter)
    }

    func test456IsBanned() async throws {
        let (client, _) = fakeClient([.json(["message": "Banned"], status: 456)])
        let error = await caught { try await client.client.balance() }
        XCTAssertEqual(error, .banned(APIError(status: 456, message: "Banned", body: ["message": "Banned"])))
    }

    func test400And500AreAPIErrorsABodyWithoutMessageGetsTheReason() async throws {
        let (client, _) = fakeClient([
            .fixture("get_api_client_v1_rotate_anon_400", status: 400), .json([:], status: 500),
        ])
        let first = await caught { try await client.client.rotate(String(repeating: "t", count: 64)) }
        XCTAssertEqual(first?.kind, "api")
        XCTAssertEqual(first?.status, 400)
        XCTAssertEqual(first?.message, "Proxy expired or doesn't exist.")
        let second = await caught { try await client.client.balance() }
        XCTAssertEqual(second, .api(APIError(status: 500, message: "Internal Server Error", body: [:])))
    }

    func testBillingQuirkHTTP200ErrorIsAPIErrorWithStatus200() async throws {
        let (client, _) = fakeClient([
            .json(["error": "Payment not found!"]), .json(["error": "WARNING_LOW_BALANCE"]),
        ])
        let error = await caught { try await client.sale.orderMany(period: 1, price: "1.00") }
        XCTAssertEqual(
            error, .api(APIError(status: 200, message: "Payment not found!", body: ["error": "Payment not found!"])))
        let second = await caught { try await client.account.checkBalance(price: "1.00", count: 1) }
        XCTAssertEqual(second?.kind, "api")
        XCTAssertEqual(second?.status, 200)
        XCTAssertEqual(second?.message, "WARNING_LOW_BALANCE")
    }

    func testNonJSONBodyIsTransportErrorWithStatusAndExcerpt() async throws {
        let html = "<html>\(String(repeating: "x", count: 600))</html>"
        let (client, _) = fakeClient([.raw(html, status: 502), .raw("<html>ok</html>")])
        let error = await caught { try await client.client.balance() }
        XCTAssertEqual(
            error,
            .transport(message: "HTTP 502: response is not JSON", status: 502, body: String(html.prefix(500))))
        let second = await caught { try await client.client.balance() }
        XCTAssertEqual(second?.kind, "transport")
        XCTAssertEqual(second?.status, 200)
    }

    func testNetworkFailureIsTransportErrorWithoutStatus() async throws {
        let (client, _) = fakeClient([.failure(URLError(.networkConnectionLost))])
        let error = await caught { try await client.client.balance() }
        guard case .transport(let message, nil, "")? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(message.hasPrefix("Network error: "), message)
    }

    func testRequestTimeoutIsTransportErrorAndTheTimeoutReachesTheTransport() async throws {
        let transport = FakeTransport([.failure(URLError(.timedOut))])
        let client = OnlineProxyClient(apiKey: "k", timeout: 15, transport: transport)
        let error = await caught { try await client.client.balance() }
        XCTAssertEqual(error, .transport(message: "Request timed out after 15 s", status: nil, body: ""))
        let timeout = await transport.calls.first?.timeout
        XCTAssertEqual(timeout, 15)
    }

    func testUnexpectedShapeIsTransportError() async throws {
        let (client, _) = fakeClient([.json(["balance": 1])])
        let error = await caught { try await client.client.balance() }
        guard case .transport(let message, 200, _)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(message.hasPrefix("Unexpected response from client/v1/balance"), message)
    }

    func test204IsNotParsed() async throws {
        let (client, transport) = fakeClient([.empty(status: 204)])
        try await client.client.setFingerprint(5, nil)
        let call = try await transport.last()
        XCTAssertEqual(call.path, "client/v1/proxies/5/fingerprint")
    }

    func testErrorDescriptions() {
        let error = OnlineProxyError.notFound(APIError(status: 404, message: "Order not found."))
        XCTAssertEqual(error.localizedDescription, "Order not found.")
        XCTAssertEqual(error.description, "HTTP 404: Order not found.")
        XCTAssertEqual(OnlineProxyError.invalidArgument(message: "bad").description, "bad")
        XCTAssertNil(error.retryAfter)
        XCTAssertNil(OnlineProxyError.transport(message: "x", status: nil, body: "").details)
    }
}
