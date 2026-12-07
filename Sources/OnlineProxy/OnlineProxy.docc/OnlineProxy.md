# ``OnlineProxy``

Swift client for the OnlineProxy API: buy mobile proxies, manage and rotate them.

## Overview

```swift
import OnlineProxy

let client = OnlineProxyClient(apiKey: "your-token")
let tariffs = try await client.client.tariffs(ProxyFilter(geoCountry: ["DE"]))
let proxy = try await client.client.order(
    filters: OrderFilter(geoCountry: ["DE"]), period: tariffs[0].period, price: tariffs[0].price)
if let url = proxy.rotateIpUrl { try await client.client.rotate(url) }
```

Test your integration offline with ``MockOnlineProxy``. Guides: <https://on-org.github.io/onlineproxy-swift-api/>.

## Topics

### Client

- ``OnlineProxyClient``
- ``ClientAPI``
- ``SaleAPI``
- ``OrdersAPI``
- ``AccountAPI``
- ``OnlineProxyError``
- ``APIError``

### Filters and shared types

- ``ProxyFilter``
- ``OrderFilter``
- ``OfferFilter``
- ``ProxyType``
- ``ProxyProtocol``
- ``Money``
- ``JSONValue``

### Client API models

- ``Balance``
- ``AvailableFilters``
- ``FilterCity``
- ``FilterOperator``
- ``Tariff``
- ``Proxy``
- ``FingerprintProfiles``

### Sale models

- ``CatalogItem``
- ``CatalogPeriod``
- ``CatalogTypePrice``
- ``Pool``
- ``PoolFilters``
- ``Offer``
- ``OfferRotation``
- ``SaleFilters``
- ``BatchOrder``
- ``BatchOrderStatus``
- ``Subscription``
- ``DeferredOrder``
- ``DeferredOrderStatus``

### Order models

- ``Order``
- ``BuyerOrder``
- ``OrderProxyRef``
- ``Cashback``
- ``BonusTransaction``
- ``Page``
- ``PageLinks``
- ``PageMeta``
- ``PageMetaLink``
- ``ProlongPeriod``
- ``ProlongStatus``
- ``IPVersion``
- ``OrderRotation``
- ``Credentials``
- ``ExternalIp``
- ``VpnConfig``
- ``Change``
- ``ProtocolChange``
- ``ProtocolChanges``
- ``ProxyRecovery``
- ``ReplaceChanges``
- ``RecoveryState``
- ``RecoveryReboot``
- ``RecoveryReplace``
- ``RecoveryStatus``
- ``Feedback``

### Account models

- ``Balances``
- ``Payment``
- ``Bonus``
- ``BalanceCheck``
- ``Fee``

### Transport

- ``Transport``
- ``TransportRequest``
- ``TransportResponse``
- ``URLSessionTransport``

### Testing

- ``MockOnlineProxy``
- ``MockOnlineProxyError``
- ``MockOffer``
- ``MockOrder``
- ``MockRequest``
