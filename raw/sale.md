# Sale

> Catalog, pools, purchases, batch orders, stock subscriptions and deferred orders — client.sale.

The sale part of the cabinet API (`https://onlineproxy.io/api/v1`). Prices are grouped into pools: one per period, country, type and price. Buy at a pool `price` exactly.

`OrderFilter(geoCountry:geoRegion:geoCity:geoOperator:type:protocol:cityRotation:)` — lists (empty = any) plus a `Bool?`. The server echoes stored filters as `SaleFilters` (every list present, `cityRotation: Bool`).

All methods except `catalog` and `countries` need a token and can throw `.auth`, `.banned`, `.rateLimit` (120 requests per minute) and `.transport`.

## catalog

Public price overview per country. No token needed.

```swift
func catalog() async throws -> [CatalogItem]
```

`CatalogItem`: `country`, `types: [CatalogTypePrice]` (`type`, `price`), `periods: [CatalogPeriod]` (`period` 1, 7 or 30, `types`). `price` is `nil` when not in stock.

```swift
let catalog = try await client.sale.catalog()
```

## countries

Country codes enabled for the catalog, sorted. No token needed. Not the list of countries in stock.

```swift
func countries() async throws -> [String]
```

```swift
let codes = try await client.sale.countries() // ["AD", "AE", …]
```

## pools

Sale pools with the stock at each price.

```swift
func pools(_ filter: ProxyFilter = ProxyFilter(), period: Int? = nil, cityRotation: Bool? = nil) async throws -> [Pool]
```

`period`: 1, 7, 14 or 30. `Pool`: `filters` (`geoCountry`, `type`), `count`, `price`, `period`.

```swift
let pools = try await client.sale.pools(ProxyFilter(geoCountry: ["DE"]), period: 7)
```

Errors: `.validation`.

## offer

What `count` purchases of a pool would get. Here the filter `type` is a single value.

```swift
func offer(filters: OfferFilter, period: Int, price: Money, count: Int) async throws -> Offer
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
        OfferFilter
      </code>
    </td>
    
    <td>
      <code>
        OrderFilter
      </code>
      
       fields with a required single <code>
        type: ProxyType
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
      Days: 1, 7, 14 or 30.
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
      A pool price.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        count
      </code>
    </td>
    
    <td>
      <code>
        Int
      </code>
    </td>
    
    <td>
      1–10.
    </td>
  </tr>
</tbody>
</table>

`Offer`: `geoCity`, `geoOperator`, `rotate: OfferRotation?` (`configurable`, `freq`), `network` (`"3g"`, `"4g"`, `"5g"`), `vpn`, `fingerprintSupported`.

```swift
let offer = try await client.sale.offer(
    filters: OfferFilter(type: .shared, geoCountry: ["US"]), period: 7, price: "5.00", count: 2)
```

Errors: `.api` 400 `No proxies available to order` (no pool at this price or not enough stock), `.validation`.

## orderMany

Buys one proxy from a pool and debits the balance (bonus balance first, up to 30 % of the price). Synchronous: returns the created order.

```swift
func orderMany(
    filters: OrderFilter = OrderFilter(), period: Int, price: Money, proxyId: Int? = nil, referrerShopId: String? = nil
) async throws -> Order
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
      Pool filters.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        period
      </code>
      
      , <code>
        price
      </code>
    </td>
    
    <td>
      <code>
        Int
      </code>
      
      , <code>
        Money
      </code>
    </td>
    
    <td>
      The pool's period and exact price.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        proxyId
      </code>
      
      , <code>
        referrerShopId
      </code>
    </td>
    
    <td>
      <code>
        Int?
      </code>
      
      , <code>
        String?
      </code>
    </td>
    
    <td>
      Showcase purchase of a seller's proxy: both together.
    </td>
  </tr>
</tbody>
</table>

```swift
let order = try await client.sale.orderMany(filters: OrderFilter(geoCountry: ["DE"]), period: 1, price: "2.50")
```

Errors: `.api` 400 `Insufficient funds.` / `No proxies available to order`, `.api` with `status` 200 for a billing error (`Payment not found!`), `.validation`.

## batchOrder

Queues the purchase of 2–10 proxies from one pool. A background job buys them; the created orders carry `batchOrderId`.

```swift
func batchOrder(filters: OrderFilter = OrderFilter(), period: Int, price: Money, count: Int) async throws -> BatchOrder
```

`BatchOrder`: `id, userId, filters, period, price, count, status, createdAt, updatedAt`; `status` is `.new` in this answer.

```swift
let batch = try await client.sale.batchOrder(
    filters: OrderFilter(geoCountry: ["US"]), period: 7, price: "5.00", count: 3)
```

Errors: `.api` 400 `Insufficient funds.` / `No proxies available to order`, `.api` status 200 (billing), `.validation`.

## subscribe

E-mail notification once matching proxies are in stock.

```swift
func subscribe(filters: OrderFilter = OrderFilter(), period: Int? = nil, email: String) async throws -> Subscription
```

An identical open subscription is returned unchanged. `Subscription`: `id, userId, email, filters, period, checkAt, satisfiedAt, createdAt, updatedAt`.

```swift
let subscription = try await client.sale.subscribe(filters: OrderFilter(geoCountry: ["FR"]), email: "me@example.com")
```

Errors: `.api` 400 `Proxy in stock` (buy instead), `.rateLimit` with `retryAfter: nil` at 25 subscriptions, `.validation`.

## deferredOrders

Your deferred orders, not paginated.

```swift
func deferredOrders(status: DeferredOrderStatus? = nil, recent: Bool? = nil) async throws -> [DeferredOrder]
```

`recent: true` — only those updated within 30 minutes. `DeferredOrderStatus`: `.new`, `.pending`, `.success`, `.missing`, `.lowBalance`, `.failed`, `.expired`.

```swift
let pending = try await client.sale.deferredOrders(status: .pending)
```

## createDeferredOrder

Saves a purchase to run after a balance top-up that references its id. No balance check, no debit now.

```swift
func createDeferredOrder(
    filters: OrderFilter = OrderFilter(), period: Int, price: Money, proxyId: Int? = nil, referrerShopId: String? = nil
) async throws -> DeferredOrder
```

`DeferredOrder`: `id, userId, paymentOrderId, shopUserId, proxyId, filters, period, price, testAllowReal, status, orderId, createdAt, updatedAt`.

```swift
let deferred = try await client.sale.createDeferredOrder(
    filters: OrderFilter(geoCountry: ["DE"]), period: 30, price: "40.00")
```

Errors: `.api` 400 `No proxies available to order` (no pool at this price), `.validation`.
