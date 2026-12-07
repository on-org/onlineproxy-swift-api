/// `client.orders` through a fake transport with the captures as answers.
import Foundation
import XCTest

@testable import OnlineProxy

final class OrdersTests: XCTestCase {
    private let recovery: JSONValue = [
        "id": 7, "order_id": 3122, "replace_allowed": false, "state": "new", "precheck": nil, "reboot": nil,
        "postcheck": nil, "replace": nil, "replace_changes": nil, "status": nil, "ticket_id": nil, "available_in": 0,
        "created_at": "2026-12-07T11:59:44.000000Z", "updated_at": "2026-12-07T11:59:44.000000Z",
    ]

    func testListReturnsThePaginatorWhole() async throws {
        let (client, transport) = fakeClient([
            .fixture("get_api_v1_orders_buyer_200"), .fixture("get_api_v1_orders_buyer_200"),
        ])
        let page = try await client.orders.list()
        XCTAssertEqual(page, try model(Page<BuyerOrder>.self, "get_api_v1_orders_buyer_200"))
        let first = try XCTUnwrap(page.data.first)
        XCTAssertEqual(first.id, 3122)
        XCTAssertEqual(first.ipVersion, .ipv4)
        XCTAssertEqual(first.bonus, "0.50")
        XCTAssertEqual(first.proxy, OrderProxyRef(id: 17836, hostname: nil))
        XCTAssertNil(first.cashback)
        XCTAssertNil(page.links.next)
        XCTAssertEqual(page.meta.perPage, 15)
        XCTAssertEqual(page.meta.links.map(\.label), ["&laquo; Previous", "1", "Next &raquo;"])
        _ = try await client.orders.list(from: "2026-12-01T00:00:00Z", to: "2026-12-31T00:00:00Z", page: 2)
        let calls = await transport.calls
        XCTAssertEqual(calls[0].path, "v1/orders/buyer")
        XCTAssertEqual(
            calls.map(\.query), [[], ["from=2026-12-01T00:00:00Z", "to=2026-12-31T00:00:00Z", "page=2"]])
    }

    func testBuyerOrderRoundTripsThroughCodable() throws {
        let page = try model(Page<BuyerOrder>.self, "get_api_v1_orders_buyer_200")
        let again = try JSONDecoder().decode(Page<BuyerOrder>.self, from: JSONEncoder().encode(page))
        XCTAssertEqual(again, page)
    }

    func testUpdateSendsProlongPeriodNullToTurnRenewalOff() async throws {
        let (client, transport) = fakeClient([
            .fixture("put_api_v1_orders_order_flow_200"), .fixture("put_api_v1_orders_order_flow_200"),
        ])
        let order = try await client.orders.update(3122, rotateIpFreq: 5, rotateCityFreq: 0, prolongPeriod: .days(7))
        XCTAssertEqual(order.id, 3122)
        _ = try await client.orders.update(3122, prolongPeriod: .off)
        let calls = await transport.calls
        XCTAssertEqual(calls[0].method, "PUT")
        XCTAssertEqual(calls[0].path, "v1/orders/3122")
        XCTAssertEqual(calls[0].json, ["rotate_ip_freq": 5, "rotate_city_freq": 0, "prolong_period": 7])
        XCTAssertEqual(calls[1].json, ["prolong_period": nil])
    }

    func testRotateReturnsRotateIpAvailableIn() async throws {
        let (client, transport) = fakeClient([.fixture("post_api_v1_orders_order_rotate_flow_202", status: 202)])
        let rotation = try await client.orders.rotate(3122)
        XCTAssertEqual(rotation, OrderRotation(rotateIpAvailableIn: 60))
        let call = try await transport.last()
        XCTAssertEqual(call.method, "POST")
        XCTAssertEqual(call.path, "v1/orders/3122/rotate")
    }

    func testCredentialsUnwrappedUnknownIsNotFound() async throws {
        let (client, transport) = fakeClient([
            .fixture("get_api_v1_orders_order_credentials_flow_200"),
            .fixture("get_api_v1_orders_order_credentials_404", status: 404),
        ])
        let credentials = try await client.orders.credentials(3122)
        XCTAssertEqual(
            credentials,
            Credentials(protocol: .socks5, host: "192.0.2.10", port: 28630, login: "user123", password: "pass123"))
        let error = await caught { try await client.orders.credentials(1) }
        XCTAssertEqual(error?.kind, "notFound")
        let calls = await transport.calls
        XCTAssertEqual(calls[0].path, "v1/orders/3122/credentials")
    }

    func testExternalIp() async throws {
        let (client, transport) = fakeClient([.json(["ip": "203.0.113.10"])])
        let ip = try await client.orders.externalIp(3122)
        XCTAssertEqual(ip, ExternalIp(ip: "203.0.113.10"))
        let call = try await transport.last()
        XCTAssertEqual(call.path, "v1/orders/3122/external-ip")
    }

    func testVpnConfigContentTypeFileNameAndBytes() async throws {
        let (client, transport) = fakeClient([
            .raw(
                "client\ndev tun\n",
                headers: [
                    "Content-Type": "text/plain; charset=UTF-8",
                    "Content-Disposition": "attachment; filename=\"config.ovpn\"",
                ])
        ])
        let file = try await client.orders.vpnConfig(3122)
        let call = try await transport.last()
        XCTAssertEqual(call.path, "v1/orders/3122/vpn-config")
        XCTAssertEqual(call.headers["Accept"], "application/json")
        XCTAssertEqual(file.contentType, "text/plain")
        XCTAssertEqual(file.filename, "config.ovpn")
        XCTAssertEqual(String(decoding: file.bytes, as: UTF8.self), "client\ndev tun\n")
    }

    func testVpnConfigZipByteForByteAJSONErrorMapsAsUsual() async throws {
        let zip = Data([0x50, 0x4b, 0x03, 0x04, 0xff, 0x00])
        let (client, _) = fakeClient([
            .data(
                zip,
                headers: [
                    "content-type": "application/zip",
                    "content-disposition": "attachment; filename=\"ovpn-config.zip\"",
                ]),
            .fixture("get_api_v1_orders_order_vpn-config_404", status: 404),
            .data(zip),
        ])
        let file = try await client.orders.vpnConfig(1)
        XCTAssertEqual(file, VpnConfig(contentType: "application/zip", filename: "ovpn-config.zip", bytes: zip))
        let error = await caught { try await client.orders.vpnConfig(2) }
        XCTAssertEqual(error?.kind, "notFound")
        XCTAssertEqual(error?.message, "Order not found.")
        let bare = try await client.orders.vpnConfig(3)
        XCTAssertEqual(bare, VpnConfig(contentType: "application/octet-stream", filename: nil, bytes: zip))
    }

    func testChangeProtocol() async throws {
        let change: JSONValue = [
            "id": 1, "order_id": 3122, "changes": ["protocol": ["from": "socks5", "to": "http"]], "created_at": "x",
            "updated_at": "x",
        ]
        let (client, transport) = fakeClient([.json(["data": change], status: 201)])
        let result = try await client.orders.changeProtocol(3122, .http)
        XCTAssertEqual(result.changes.protocol, Change(from: .socks5, to: .http))
        XCTAssertNil(result.changes.port)
        let call = try await transport.last()
        XCTAssertEqual(call.path, "v1/orders/3122/protocol-change")
        XCTAssertEqual(call.json, ["protocol": "http"])
    }

    func testRecover() async throws {
        let (client, transport) = fakeClient([.json(["data": recovery], status: 201)])
        let result = try await client.orders.recover(3122, replaceAllowed: false)
        XCTAssertEqual(result.id, 7)
        XCTAssertEqual(result.state, .new)
        XCTAssertNil(result.status)
        XCTAssertNil(result.replaceChanges)
        let call = try await transport.last()
        XCTAssertEqual(call.path, "v1/orders/3122/recover")
        XCTAssertEqual(call.json, ["replace_allowed": false])
    }

    func testRecoveryAndReplaceChangesFromAnEmptyListOrAnObject() async throws {
        var replaced = recovery
        if case .object(var object) = replaced {
            object["replace_changes"] = ["port": ["from": 1, "to": 2]]
            object["status"] = "success"
            replaced = .object(object)
        }
        var unchanged = recovery
        if case .object(var object) = unchanged {
            object["replace_changes"] = []
            unchanged = .object(object)
        }
        let (client, transport) = fakeClient([.json(["data": replaced]), .json(["data": unchanged])])
        let first = try await client.orders.recovery(7)
        XCTAssertEqual(first.replaceChanges?.port, Change(from: 1, to: 2))
        XCTAssertEqual(first.status, .success)
        let second = try await client.orders.recovery(7)
        XCTAssertNotNil(second.replaceChanges)
        XCTAssertNil(second.replaceChanges?.login)
        let calls = await transport.calls
        XCTAssertEqual(calls[0].method, "GET")
        XCTAssertEqual(calls[0].path, "v1/proxy-recoveries/7")
    }

    func testFeedbackAndThe422Capture() async throws {
        let fb: JSONValue = [
            "id": 1, "order_id": 3122, "rating": true, "review": "Works fine", "created_at": "x", "updated_at": "x",
        ]
        let (client, transport) = fakeClient([
            .json(["data": fb], status: 201), .fixture("post_api_v1_orders_order_feedback_flow_422", status: 422),
        ])
        let result = try await client.orders.feedback(3122, rating: true, review: "Works fine")
        XCTAssertEqual(result.rating, true)
        XCTAssertEqual(result.review, "Works fine")
        let error = await caught { try await client.orders.feedback(3122) }
        XCTAssertEqual(error?.kind, "validation")
        XCTAssertEqual(error?.errors, ["rating": ["The rating field must be true or false."]])
        let calls = await transport.calls
        XCTAssertEqual(calls[0].path, "v1/orders/3122/feedback")
        XCTAssertEqual(calls[0].json, ["rating": true, "review": "Works fine"])
        XCTAssertEqual(calls[1].json, [:])
    }
}
