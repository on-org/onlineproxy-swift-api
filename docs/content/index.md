---
title: onlineproxy-swift-api
description: Swift client for the OnlineProxy API — buy mobile proxies, manage and rotate them. async/await, Sendable, zero dependencies.
---

## Install

Swift 5.9 or newer; macOS 12, iOS 15, tvOS 15, watchOS 8 or Linux. The client uses `URLSession` and has no dependencies. Add the package with Swift Package Manager:

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/on-org/onlineproxy-swift-api.git", from: "1.0.0"),
],
targets: [
    .target(name: "MyApp", dependencies: [.product(name: "OnlineProxy", package: "onlineproxy-swift-api")]),
]
```

In Xcode: **File → Add Package Dependencies…**, enter `https://github.com/on-org/onlineproxy-swift-api.git`, add the `OnlineProxy` library.

## Quick start

Check the balance, pick a tariff, buy a proxy, rotate its IP.

```swift
import OnlineProxy

let client = OnlineProxyClient(apiKey: "your-token")

let balance = try await client.client.balance()
print("balance: \(balance.balance) USD")

let filters = OrderFilter(geoCountry: ["DE"], type: [.private])
let tariffs = try await client.client.tariffs(ProxyFilter(geoCountry: ["DE"], type: [.private]))
guard let tariff = tariffs.first else { fatalError("nothing on sale") }

// The price must be the current tariff price; the balance is charged.
let proxy = try await client.client.order(filters: filters, period: tariff.period, price: tariff.price)
print("\(proxy.protocol)://\(proxy.login ?? ""):\(proxy.password ?? "")@\(proxy.host):\(proxy.port)")

if let url = proxy.rotateIpUrl { try await client.client.rotate(url) }
```

## Client options

```swift
import OnlineProxy

let client = OnlineProxyClient(
    apiKey: "your-token",
    lang: "en",
    timeout: 15
)
```

| Parameter | Type | Default | Description |
|---|---|---|---|
| `apiKey` | `String?` | `nil` | API token (`<id>\|<secret>`), sent as `Authorization: Bearer <apiKey>`, never in the URL. Not needed for `client.rotate`, `sale.catalog`, `sale.countries`. |
| `baseURL` | `URL` | `https://onlineproxy.io/api/` | API root; the client appends `client/v1/…` or `v1/…`. Trailing slash optional. |
| `lang` | `String?` | `nil` | Language of server messages (`lang` query parameter), e.g. `en`, `ru`. `nil`: the account language. |
| `timeout` | `TimeInterval` | `30` | Per-request timeout, seconds. |
| `transport` | `any Transport` | `URLSessionTransport()` | Sends the HTTP requests: your own `URLSession` (proxy, custom TLS), or a fake in tests. |

Every request sends `Accept: application/json` and `User-Agent: onlineproxy-swift-api/<version>`.

`OnlineProxyClient` is an immutable `Sendable` struct: create it once and share it between tasks. Sections: [`client.client`](/client) (Client API: buy one proxy, manage, rotate), [`client.sale`](/sale) (catalog, pools, batch and deferred purchases), [`client.orders`](/orders) (bought orders), [`client.account`](/account) (balances, config). Offline testing: [MockOnlineProxy](/testing).

Models are `Codable`, `Sendable` and `Hashable` structs with camelCase names (`rotateIpUrl`, `geoCountry`). Money is a `Money` (`String`, `"2.50"`) — never a float — except `account.payment()` amounts and `account.fee().percent`, which the server sends as numbers and arrive as `Decimal`; dates are ISO-8601 strings. The `{ "data": … }` wrapper of the `v1` API is removed, except for the paginated `orders.list()`. The lists of `client.filters()` are always arrays (the server may send objects with numeric keys).

Filters are `ProxyFilter(geoCountry:geoRegion:geoCity:geoOperator:type:protocol:)` (lists; empty = any), `OrderFilter` adds `cityRotation`, `OfferFilter` takes a single `type`.

### Transport

Implement `Transport` to send the requests yourself:

```swift
public protocol Transport: Sendable {
    func send(_ request: TransportRequest) async throws -> TransportResponse
}
```

`TransportRequest` carries `method`, `url`, `headers`, `body` and `timeout`; return every HTTP status as a `TransportResponse(status:headers:body:)` and throw only when no response arrived (`URLError(.timedOut)` is reported as a request timeout).

```swift
import Foundation
import OnlineProxy

let configuration = URLSessionConfiguration.ephemeral
configuration.connectionProxyDictionary = [:] // your proxy settings
let client = OnlineProxyClient(
    apiKey: "your-token",
    transport: URLSessionTransport(session: URLSession(configuration: configuration))
)
```

## Error handling

Every error is an `OnlineProxyError`. Branch on the case or `status`, never on `message`: it is localized. API cases carry an `APIError` (`status`, `message`, `errors`, `body`).

| Case | When |
|---|---|
| `.api(APIError)` | Any other error answer: 400 business refusals, 500, and HTTP 200 `{"error": "…"}` (billing errors of `sale.orderMany`, `sale.batchOrder`, `account.checkBalance`). |
| `.auth(APIError)` | 401 (missing or wrong token, API access disabled, IP not allowed) or 403 (another account's resource). |
| `.banned(APIError)` | 456: the account is banned. |
| `.notFound(APIError)` | 404: unknown id. |
| `.validation(APIError)` | 422; `errors` maps a field path (`filters.type`) to messages. |
| `.rateLimit(APIError, retryAfter: Int?)` | 429: rate limit (60/min Client API, 120/min `v1`) or a per-proxy cooldown. `retryAfter` is `nil` without `Retry-After`. |
| `.transport(message:status:body:)` | Network error, request timeout, or a body that is not JSON. `status` is `nil` without a response, `body` holds the first 500 characters. |
| `.invalidArgument(message:)` | A path id below 1; nothing was sent. |

`error.status`, `error.message`, `error.errors` and `error.retryAfter` read every case.

```swift
import OnlineProxy

do {
    _ = try await client.orders.rotate(3122)
} catch OnlineProxyError.rateLimit(_, let retryAfter) {
    print("retry in \(retryAfter ?? 60) s")
} catch OnlineProxyError.validation(let error) {
    print(error.errors)
}
```
