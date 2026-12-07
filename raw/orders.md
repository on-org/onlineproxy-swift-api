# Orders

> Bought orders — list, settings, rotation, credentials, VPN config, protocol change, recovery, feedback — client.orders.

An order is a bought proxy; its `id` is the proxy `id` of the [Client API](/client).

`Order`: `id, proxyId, userId, login, password, protocol, host, port, ipVersion, private, geoCountry, geoRegion, geoCity, geoOperator, rotateIpToken, rotateIpFreq, ipRotatedAt, cityRotation, rotateCityFreq, cityRotatedAt, credentialsChangedAt, credentialsChangeSeenAt, fingerprint, price, fee, income, bonus, prolongPeriod, prolongStatus, prolongOrderId, period, batchOrderId, stopAt, createdAt, updatedAt`. Money fields are `Money` strings.

All methods can throw `.auth` (401, or 403 for another account's order), `.notFound`, `.banned`, `.rateLimit` and `.transport`.

## list

Your orders, newest first, 15 per page.

```swift
func list(from: String? = nil, to: String? = nil, page: Int? = nil) async throws -> Page<BuyerOrder>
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
        from
      </code>
      
      , <code>
        to
      </code>
    </td>
    
    <td>
      <code>
        String?
      </code>
    </td>
    
    <td>
      Creation time bounds, inclusive. Prefer ISO-8601 with an offset: a value without one is read as UTC+3.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        page
      </code>
    </td>
    
    <td>
      <code>
        Int?
      </code>
    </td>
    
    <td>
      From 1.
    </td>
  </tr>
</tbody>
</table>

`Page<Item>`: `data: [Item]`, `links` (`first`, `last`, `prev`, `next`), `meta` (`currentPage`, `from`, `lastPage`, `links`, `path`, `perPage`, `to`, `total`). `BuyerOrder` is an `Order` (its fields read directly: `buyerOrder.id`) plus `proxy`, `cashback`, `debitBonusTransaction`, `creditBonusTransaction`.

```swift
let page = try await client.orders.list(page: 1)
print("\(page.meta.total) orders")
```

## update

Changes rotation intervals and auto-renewal; `nil` keeps the value.

```swift
func update(_ id: Int, rotateIpFreq: Int? = nil, rotateCityFreq: Int? = nil, prolongPeriod: ProlongPeriod? = nil)
    async throws -> Order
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
      Minutes, 0–60; <code>
        0
      </code>
      
       — off.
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
      Hours: 0, 2, 8, 12 or 24; <code>
        0
      </code>
      
       — off.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        prolongPeriod
      </code>
    </td>
    
    <td>
      <code>
        ProlongPeriod?
      </code>
    </td>
    
    <td>
      <code>
        .days(n)
      </code>
      
      : auto-renewal period; <code>
        .off
      </code>
      
       turns it off.
    </td>
  </tr>
</tbody>
</table>

```swift
let order = try await client.orders.update(id, prolongPeriod: .days(30))
```

Errors: `.validation` (`The selected renewal period is not available.`, `Renewal is not available.`), `.api` 400 `Proxy expired.`.

## rotate

Queues an IP rotation. Once per 60 s per order.

```swift
func rotate(_ id: Int) async throws -> OrderRotation
```

```swift
let next = try await client.orders.rotate(id).rotateIpAvailableIn
```

Errors: `.rateLimit` (cooldown), `.api` 400 (no IP rotation, or not active).

## credentials

Current connection settings of an active order. 10 requests per minute per user.

```swift
func credentials(_ id: Int) async throws -> Credentials
```

`Credentials`: `protocol`, `host`, `port`, `login`, `password`.

```swift
let credentials = try await client.orders.credentials(id)
print("\(credentials.host):\(credentials.port)")
```

Errors: `.api` 400 `Order is not on sale`.

## externalIp

The IP address seen through the proxy. Can take about 10 s.

```swift
func externalIp(_ id: Int) async throws -> ExternalIp
```

```swift
let ip = try await client.orders.externalIp(id).ip
```

Errors: `.api` 400 (not active, IP not determined).

## vpnConfig

Downloads the OpenVPN configuration of an active order whose provider supports it.

```swift
func vpnConfig(_ id: Int) async throws -> VpnConfig
```

`VpnConfig`: `contentType` (`text/plain` for a `config.ovpn`, or `application/zip`, depending on the provider), `filename: String?`, `bytes: Data`.

```swift
import Foundation

let file = try await client.orders.vpnConfig(id)
try file.bytes.write(to: URL(fileURLWithPath: file.filename ?? "config.ovpn"))
```

Errors: `.api` 400 (not active, no VPN), `.api` 500 (invalid provider answer).

## changeProtocol

Switches the proxy to another protocol, at most twice per order. Credentials or even the proxy may change: apply the `to` values.

```swift
func changeProtocol(_ id: Int, _ protocol: ProxyProtocol) async throws -> ProtocolChange
```

`ProtocolChange`: `id, orderId, changes, createdAt, updatedAt`; `changes` has optional `protocol`, `login`, `password`, `host`, `port`, `proxyId`, each a `Change` (`from`, `to`).

```swift
let changes = try await client.orders.changeProtocol(id, .socks5).changes
```

Errors: `.api` 400 `Protocol change is not available.`, `.rateLimit` (a change in progress, `retryAfter: nil`), `.validation`.

## recover

Queues a recovery of a non-working private proxy: health check, reboot, check again and, with `replaceAllowed`, a replacement.

```swift
func recover(_ id: Int, replaceAllowed: Bool) async throws -> ProxyRecovery
```

`ProxyRecovery`: `id, orderId, replaceAllowed, state, precheck, reboot, postcheck, replace, replaceChanges, status, ticketId, availableIn, createdAt, updatedAt`. `status` is `nil` while in progress.

```swift
let recovery = try await client.orders.recover(id, replaceAllowed: false)
```

Errors: `.api` 400 `Recovery is not supported.` / `Order is not on sale`, `.rateLimit` (the previous recovery is not finished, or the reboot interval).

## recovery

A recovery; poll it until `status` is not `nil`.

```swift
func recovery(_ recoveryId: Int) async throws -> ProxyRecovery
```

```swift
let status = try await client.orders.recovery(7).status
```

Errors: `.notFound` `ProxyRecovery not found.`.

## feedback

Creates the order feedback, or updates it; `nil` keeps the value.

```swift
func feedback(_ id: Int, rating: Bool? = nil, review: String? = nil) async throws -> Feedback
```

`Feedback`: `id, orderId, rating, review, createdAt, updatedAt`. `review` is 4–255 characters.

```swift
_ = try await client.orders.feedback(id, rating: true, review: "Stable and fast")
```

Errors: `.validation`.
