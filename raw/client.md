# Client API

> Balance, tariffs, buying one proxy, managing and rotating proxies — client.client.

The Client API (`https://onlineproxy.io/api/client/v1`) is the minimal integration: check prices, buy one proxy, manage it. A proxy here is the same object as an order in [`client.orders`](/orders): `proxy.id` works there too.

`ProxyFilter(geoCountry:geoRegion:geoCity:geoOperator:type:protocol:)` — lists, empty = any value; `type` is `[ProxyType]` (`.private`, `.shared`), `protocol` is `[ProxyProtocol]` (`.http`, `.socks5`).

`Proxy`: `id, login, password, protocol, host, port, geoCountry, geoCity, geoOperator, private, rotateIpUrl, rotateIpFreq, rotateIpFreqOptions, cityRotation, rotateCityFreq, startAt, stopAt`. `login`/`password`/`geoCity`/`geoOperator` are optional; `rotateIpUrl` is `nil` when the IP cannot be rotated on demand.

All methods can throw `.auth` (401), `.banned` (456), `.rateLimit` (429, 60 requests per minute) and `.transport`.

## balance

Account balance in USD.

```swift
func balance() async throws -> Balance
```

`balance` is a decimal string with 2 decimals, negative when below zero.

```swift
let balance = try await client.client.balance().balance // "97.50"
```

## filters

Filter values of the proxies available for purchase under the given filters.

```swift
func filters(_ filter: ProxyFilter = ProxyFilter()) async throws -> AvailableFilters
```

`AvailableFilters`: `geoCountry: [String?]`, `geoRegion: [String?]`, `geoCity: [FilterCity]` (`geoCity`, `geoCountry`), `geoOperator: [FilterOperator]` (`geoOperator`, `geoCountry`), `type`, `protocol`. The server may send any list as an object with numeric keys (`{"0": "RU", "2": "BG"}`); the client always returns arrays, in order.

```swift
let cities = try await client.client.filters(ProxyFilter(geoCountry: ["DE"])).geoCity
```

Errors: `.validation` for malformed filters.

## tariffs

Purchase periods under the filters with their current minimum price.

```swift
func tariffs(_ filter: ProxyFilter = ProxyFilter()) async throws -> [Tariff]
```

`[]` when nothing is available. `Tariff`: `period`, `price`; pass them unchanged to `order`.

```swift
let tariffs = try await client.client.tariffs(ProxyFilter(geoCountry: ["DE"], type: [.private]))
```

## order

Buys one proxy and charges the balance. Not idempotent: each call buys a new proxy.

```swift
func order(filters: OrderFilter = OrderFilter(), period: Int, price: Money) async throws -> Proxy
```

<table>
<thead>
  <tr>
    <th>
      Param
    </th>
    
    <th>
      Type
    </th>
    
    <th>
      Description
    </th>
  </tr>
</thead>

<tbody>
  <tr>
    <td>
      <code>
        filters
      </code>
    </td>
    
    <td>
      <code>
        OrderFilter
      </code>
    </td>
    
    <td>
      <code>
        ProxyFilter
      </code>
      
       fields plus <code>
        cityRotation: Bool?
      </code>
      
       (<code>
        true
      </code>
      
       — only proxies with city rotation). Use the same filters as for <code>
        tariffs
      </code>
      
      .
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        period
      </code>
    </td>
    
    <td>
      <code>
        Int
      </code>
    </td>
    
    <td>
      Days, a <code>
        period
      </code>
      
       of <code>
        tariffs()
      </code>
      
      .
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        price
      </code>
    </td>
    
    <td>
      <code>
        Money
      </code>
    </td>
    
    <td>
      Must equal the current <code>
        price
      </code>
      
       of that period for the same filters (higher too is refused).
    </td>
  </tr>
</tbody>
</table>

```swift
let proxy = try await client.client.order(filters: OrderFilter(geoCountry: ["DE"]), period: 1, price: "2.50")
```

Errors: `.api` 400 `No proxies available to order` (nothing matches, or the price is not the current one) or `Low Balance`; `.validation` (a missing period, a price that is not a string).

## proxies

Your proxies, without pagination, in no guaranteed order.

```swift
func proxies(expired: Bool? = nil) async throws -> [Proxy]
```

Default: active proxies. `expired: true`: only finished ones (expired or refunded). Proxies of auto-renewal orders that have not started are in neither list.

```swift
let active = try await client.client.proxies()
let finished = try await client.client.proxies(expired: true)
```

## proxy

One proxy, in any state.

```swift
func proxy(_ id: Int) async throws -> Proxy
```

```swift
let proxy = try await client.client.proxy(id)
```

Errors: `.notFound`, `.auth` 403 (another account's proxy).

## updateProxy

Changes the automatic IP and city rotation frequency. `0` disables it; `nil` keeps the value.

```swift
func updateProxy(_ id: Int, rotateIpFreq: Int? = nil, rotateCityFreq: Int? = nil) async throws -> Proxy
```

<table>
<thead>
  <tr>
    <th>
      Param
    </th>
    
    <th>
      Type
    </th>
    
    <th>
      Description
    </th>
  </tr>
</thead>

<tbody>
  <tr>
    <td>
      <code>
        rotateIpFreq
      </code>
    </td>
    
    <td>
      <code>
        Int?
      </code>
    </td>
    
    <td>
      Minutes, 0–60. Non-zero needs <code>
        rotateIpUrl
      </code>
      
      .
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        rotateCityFreq
      </code>
    </td>
    
    <td>
      <code>
        Int?
      </code>
    </td>
    
    <td>
      Hours: 0, 2, 8, 12 or 24. Non-zero needs <code>
        cityRotation
      </code>
      
      .
    </td>
  </tr>
</tbody>
</table>

```swift
let proxy = try await client.client.updateProxy(id, rotateIpFreq: 5)
```

Errors: `.validation` (out of range, unsupported rotation), `.api` 400 `Proxy expired.`, `.notFound`.

## rotateCity

Queues a change of the proxy server within the same city. Once per 180 s per proxy.

```swift
func rotateCity(_ id: Int) async throws
```

```swift
try await client.client.rotateCity(id)
```

Errors: `.rateLimit` (cooldown; `retryAfter` holds the seconds left), `.api` 400 (no city rotation, or not active).

## fingerprintProfiles

TCP-fingerprint profiles a private proxy supports, and the current one.

```swift
func fingerprintProfiles(_ id: Int) async throws -> FingerprintProfiles
```

```swift
let fingerprints = try await client.client.fingerprintProfiles(id)
print(fingerprints.profiles, fingerprints.current ?? "default")
```

Errors: `.api` 400 `Provider doesn't support fingerprint.` (shared proxy or provider without fingerprints).

## setFingerprint

Sets the TCP-fingerprint profile, or resets it to the provider default with `nil`.

```swift
func setFingerprint(_ id: Int, _ value: String?) async throws
```

```swift
try await client.client.setFingerprint(id, "Windows 7")
try await client.client.setFingerprint(id, nil)
```

Errors: `.validation` (`Invalid fingerprint value.`), `.api` 400 (not active, provider error).

## rotate

Queues an IP rotation of the proxy. Once per 120 s per proxy. Authorized by the proxy's rotation token, not by the API token: no `Authorization` header is sent.

```swift
func rotate(_ tokenOrURL: String) async throws
```

Pass the whole `rotateIpUrl` or its `token` value. Anyone with that URL can rotate the IP: keep it secret.

```swift
let proxy = try await client.client.proxy(id)
if let url = proxy.rotateIpUrl { try await client.client.rotate(url) }
```

Returning means the rotation is queued, not done. Errors: `.rateLimit` (cooldown), `.api` 400 `Proxy expired or doesn't exist.`, `.validation` (a missing or malformed token).
