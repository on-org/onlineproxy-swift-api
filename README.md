# onlineproxy-swift-api

[![CI](https://github.com/on-org/onlineproxy-swift-api/actions/workflows/ci.yml/badge.svg)](https://github.com/on-org/onlineproxy-swift-api/actions/workflows/ci.yml)
[![Swift versions](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fon-org%2Fonlineproxy-swift-api%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/on-org/onlineproxy-swift-api)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fon-org%2Fonlineproxy-swift-api%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/on-org/onlineproxy-swift-api)

Swift client for the [OnlineProxy](https://onlineproxy.io) API: buy mobile proxies, manage and rotate them.
async/await, `Sendable`, zero dependencies (`URLSession`). Swift 5.9+, macOS 12, iOS 15, tvOS 15, watchOS 8, Linux.

```swift
// Package.swift
.package(url: "https://github.com/on-org/onlineproxy-swift-api.git", from: "1.0.0"),
// target dependencies
.product(name: "OnlineProxy", package: "onlineproxy-swift-api"),
```

```swift
import OnlineProxy

let client = OnlineProxyClient(apiKey: "your-token")

let balance = try await client.client.balance()
let filters = OrderFilter(geoCountry: ["DE"])
if let tariff = try await client.client.tariffs(ProxyFilter(geoCountry: ["DE"])).first {
    let proxy = try await client.client.order(filters: filters, period: tariff.period, price: tariff.price)
    print("balance \(balance.balance) USD, proxy \(proxy.host):\(proxy.port)")
    if let url = proxy.rotateIpUrl { try await client.client.rotate(url) }
}
```

## Testing

`MockOnlineProxy` is a built-in offline fake of the API: test your integration without network, token or money.
More in the [testing guide](https://on-org.github.io/onlineproxy-swift-api/testing).

```swift
import OnlineProxy

let mock = try MockOnlineProxy(balance: "10.00")
let client = mock.client()

let proxy = try await client.client.order(filters: OrderFilter(geoCountry: ["DE"]), period: 1, price: "2.50")
precondition(mock.balance() == "7.50")
let url = proxy.rotateIpUrl!
try await client.client.rotate(url)
do {
    try await client.client.rotate(url)
    preconditionFailure("expected the 120 s cooldown")
} catch OnlineProxyError.rateLimit(_, let retryAfter) {
    precondition(retryAfter == 120)
}
mock.advanceClock(120)
try await client.client.rotate(url)
```

Documentation: **https://on-org.github.io/onlineproxy-swift-api/** · API reference: [Swift Package Index](https://swiftpackageindex.com/on-org/onlineproxy-swift-api/documentation/onlineproxy) · Changes: [CHANGELOG.md](CHANGELOG.md) · License: Apache-2.0
