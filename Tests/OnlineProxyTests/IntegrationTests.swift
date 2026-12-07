// Opt-in integration test against a LOCAL backend, read-only calls only. Skipped unless both are set:
//   ONLINEPROXY_IT_BASE=http://onlinesim-mobile-proxy-reseller.test/api/  ONLINEPROXY_IT_KEY=<token>
// A non-local host is refused.
import Foundation
import XCTest

@testable import OnlineProxy

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class IntegrationTests: XCTestCase {
    private struct Env {
        let base: URL
        let key: String
    }

    private func env() throws -> Env {
        let vars = ProcessInfo.processInfo.environment
        guard let base = vars["ONLINEPROXY_IT_BASE"].flatMap(URL.init(string:)), let key = vars["ONLINEPROXY_IT_KEY"],
            !key.isEmpty
        else { throw XCTSkip("ONLINEPROXY_IT_BASE / ONLINEPROXY_IT_KEY not set") }
        let host = base.host ?? ""
        guard host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".test") || host.hasSuffix(".localhost")
        else { throw XCTSkip("refusing non-local integration host \(host)") }
        return Env(base: base, key: key)
    }

    private func client(_ env: Env, key: String?) -> OnlineProxyClient {
        OnlineProxyClient(apiKey: key, baseURL: env.base, transport: insecureTransport)
    }

    func testReadOnly() async throws {
        let env = try env()
        let client = client(env, key: env.key)

        let balance = try await client.client.balance()
        XCTAssertNotNil(toCents(balance.balance), balance.balance)
        _ = try await client.client.filters()
        for tariff in try await client.client.tariffs() { XCTAssertNotNil(toCents(tariff.price), tariff.price) }
        _ = try await client.client.proxies()
        let page = try await client.orders.list()
        XCTAssertEqual(page.meta.perPage, 15)
        _ = try await client.account.payment()
        _ = try await client.account.periods()
        _ = try await client.account.fee()

        let anon = self.client(env, key: nil)
        _ = try await anon.sale.catalog()
        _ = try await anon.sale.countries()

        let wrong = await caught { try await self.client(env, key: "0|wrong").client.balance() }
        XCTAssertEqual(wrong?.kind, "auth")
    }
}

/// Test-only transport: local backends use a self-signed certificate. Not part of the SDK API.
/// On Linux (no `SecTrust`) it is the default transport, so the local certificate must be trusted there.
private let insecureTransport: any Transport = {
    #if canImport(Security)
        URLSessionTransport(
            session: URLSession(configuration: .ephemeral, delegate: TrustAllDelegate(), delegateQueue: nil))
    #else
        URLSessionTransport()
    #endif
}()

#if canImport(Security)
    private final class TrustAllDelegate: NSObject, URLSessionDelegate, Sendable {
        func urlSession(
            _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            if let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }
#endif
