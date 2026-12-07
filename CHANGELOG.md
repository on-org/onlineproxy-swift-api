# Changelog

## 1.0.0

First release of the Swift SDK for the OnlineProxy API, a port of `onlinesim-swift-api` on the OnlineProxy SDK contract (the JS SDK `onlineproxy-js-api` 2.0.0 is the reference). SwiftPM package, product `OnlineProxy`, distributed by git tags.

### Added

- `OnlineProxyClient(apiKey:baseURL:lang:timeout:transport:)` (`baseURL` default `https://onlineproxy.io/api/`, the API root; `timeout` in seconds) with the sections `client` (Client API), `sale`, `orders`, `account`. Every method is `async throws`; the client and every model are `Sendable` (complete strict concurrency, built in the Swift 6 language mode in CI).
- Swift 5.9+, macOS 12, iOS 15, tvOS 15, watchOS 8 and Linux (`FoundationNetworking`). Zero dependencies.
- The token is sent as `Authorization: Bearer <token>` (never in the URL; not sent by `client.rotate`, `sale.catalog`, `sale.countries`), plus `Accept: application/json` and `User-Agent: onlineproxy-swift-api/<version>` on every request. Query lists with brackets (`geo_country[]`), nested `filters[…]` for `sale.offer`, booleans `1`/`0`, unset parameters omitted.
- `Transport` protocol (`send(_:) async throws -> TransportResponse`, the response carries headers) with the default `URLSessionTransport`.
- Errors: one `OnlineProxyError` enum by HTTP status — `.api` (400, 500, …, and the billing quirk HTTP 200 `{"error": …}`), `.auth` (401/403), `.banned` (456), `.notFound` (404), `.validation` (422, `errors` by field), `.rateLimit(_, retryAfter:)` (429, `Retry-After`), `.transport(message:status:body:)` (network, timeout, non-JSON body), `.invalidArgument` (path id < 1) — with `status`, `message`, `errors`, `retryAfter` and the `APIError` details (`body`).
- `client`: `balance`, `filters` (lists sent as objects with numeric keys normalized to arrays), `tariffs`, `order`, `proxies`, `proxy`, `updateProxy`, `rotateCity`, `fingerprintProfiles`, `setFingerprint`, `rotate` (token or the whole `rotate_ip_url`).
- `sale`: `catalog`, `countries`, `pools`, `offer`, `orderMany`, `batchOrder`, `subscribe`, `deferredOrders`, `createDeferredOrder`.
- `orders`: `list` (the paginator whole), `update` (`ProlongPeriod.days(_)` / `.off`), `rotate`, `credentials`, `externalIp`, `vpnConfig` (content type, file name, bytes), `changeProtocol`, `recover`, `recovery`, `feedback`.
- `account`: `payment`, `checkBalance`, `periods`, `fee`.
- Codable models mirroring the OpenAPI specs with Swift names (`rotateIpUrl`, `geoCountry`, …): money stays a decimal `String` (`Money`), `account.payment()` amounts and `fee().percent` are `Decimal`, dates stay ISO-8601 strings; the `{data: …}` wrapper of `v1` is removed except for `orders.list()`.
- `MockOnlineProxy`: a built-in, in-process fake of the API for testing integrations offline — balance, offers with stock, orders, cooldowns on an injected clock (`advanceClock`), `failNext` / `failNextTransport`, request log, `reset`. `mock.client()` returns a normal `OnlineProxyClient` wired to it. See the [testing guide](https://on-org.github.io/onlineproxy-swift-api/testing).
- DocC comments on the public API, `.spi.yml` for Swift Package Index.
- Offline XCTest suite (fake transport with the captured live answers, mock tests through the real client), docs examples compiled against the package, opt-in read-only integration test (`ONLINEPROXY_IT_BASE` / `ONLINEPROXY_IT_KEY`, local hosts only), CI on macOS (latest Xcode, plus iOS/tvOS/watchOS builds and DocC) and Linux (Swift 5.9 and latest), `swift format lint --strict`, smoke test of the package from a clean copy, documentation site (Nuxt Content).
