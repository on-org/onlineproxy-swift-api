# Testing

> Test your integration offline with MockOnlineProxy — no network, token or money.

`MockOnlineProxy` is an in-process fake of the OnlineProxy API that ships with the package. It is a `Transport` that answers like the real backend — same shapes, same statuses and messages, `Retry-After` on cooldowns — and keeps a balance, offers, orders and their rotation times. Your code talks to a normal `OnlineProxyClient`, so nothing in it changes for tests. It is deterministic: ids, logins, ports and rotation tokens come from a counter, and time stands still until you call `advanceClock`.

## Setup

```swift
import OnlineProxy

let mock = try MockOnlineProxy(balance: "10.00")
let client = mock.client() // an OnlineProxyClient wired to the mock
```

```swift
init(
    apiKey: String = "mock-key",
    balance: Money = "100.00",
    offers: [MockOffer] = MockOnlineProxy.defaultOffers,
    clock: Date = MockOnlineProxy.defaultClock // 2026-01-01T00:00:00Z
) throws // MockOnlineProxyError for a balance that is not a decimal string
```

<table>
<thead>
  <tr>
    <th>
      Parameter
    </th>
    
    <th>
      Default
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
        apiKey
      </code>
    </td>
    
    <td>
      <code>
        "mock-key"
      </code>
    </td>
    
    <td>
      Token the mock accepts. <code>
        mock.client()
      </code>
      
       uses it; <code>
        mock.client(apiKey: "x")
      </code>
      
       tests a wrong one (401).
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        balance
      </code>
    </td>
    
    <td>
      <code>
        "100.00"
      </code>
    </td>
    
    <td>
      Starting balance, USD, a decimal string.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        offers
      </code>
    </td>
    
    <td>
      DE private and US shared, see below
    </td>
    
    <td>
      What is on sale.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        clock
      </code>
    </td>
    
    <td>
      <code>
        2026-01-01T00:00:00Z
      </code>
    </td>
    
    <td>
      Start of the mock clock; it moves only with <code>
        advanceClock
      </code>
      
      .
    </td>
  </tr>
</tbody>
</table>

`MockOffer(country:type:operator:city:region:protocol:prices:stock:cityRotation:)`; `prices` maps a period to a price (`[1: "2.50"]`), `region` defaults to the city, `cityRotation` to `true` for private offers. Defaults:

<table>
<thead>
  <tr>
    <th>
      country
    </th>
    
    <th>
      type
    </th>
    
    <th>
      operator / city
    </th>
    
    <th>
      prices (1 / 7 / 30 days)
    </th>
    
    <th>
      stock
    </th>
    
    <th>
      city rotation
    </th>
  </tr>
</thead>

<tbody>
  <tr>
    <td>
      <code>
        DE
      </code>
    </td>
    
    <td>
      <code>
        .private
      </code>
    </td>
    
    <td>
      Vodafone / Berlin
    </td>
    
    <td>
      <code>
        2.50
      </code>
      
       / <code>
        12.00
      </code>
      
       / <code>
        40.00
      </code>
    </td>
    
    <td>
      5
    </td>
    
    <td>
      yes
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        US
      </code>
    </td>
    
    <td>
      <code>
        .shared
      </code>
    </td>
    
    <td>
      Verizon / New York
    </td>
    
    <td>
      <code>
        0.90
      </code>
      
       / <code>
        5.00
      </code>
      
       / <code>
        18.00
      </code>
    </td>
    
    <td>
      5
    </td>
    
    <td>
      no
    </td>
  </tr>
</tbody>
</table>

`mock.client(apiKey:lang:timeout:)` takes the usual [client options](/#client-options) except `baseURL` and `transport`. To build the client yourself, pass `mock.transport` (the mock itself) as `transport`; any `baseURL` works:

```swift
import OnlineProxy

let mock = try MockOnlineProxy()
let client = OnlineProxyClient(apiKey: "mock-key", transport: mock.transport)
```

`MockOnlineProxy` is a `Sendable` final class: its state is one value behind one lock, so the helpers below are synchronous and the mock can serve concurrent requests.

## A full example

Buy a proxy, rotate its IP, hit the 120-second cooldown, move the clock, rotate again. No sleeping: the cooldown follows the mock clock.

```swift
import OnlineProxy
import XCTest

final class RotationTests: XCTestCase {
    func testRotatesWaitsOutTheCooldownRotatesAgain() async throws {
        let mock = try MockOnlineProxy(balance: "10.00")
        let client = mock.client()

        let filter = ProxyFilter(geoCountry: ["DE"])
        let tariffs = try await client.client.tariffs(filter)
        let tariff = try XCTUnwrap(tariffs.first)
        let proxy = try await client.client.order(
            filters: OrderFilter(geoCountry: ["DE"]), period: tariff.period, price: tariff.price)
        XCTAssertEqual(mock.balance(), "7.50")

        let url = try XCTUnwrap(proxy.rotateIpUrl)
        try await client.client.rotate(url)
        do {
            try await client.client.rotate(url)
            XCTFail("expected the cooldown")
        } catch let error as OnlineProxyError {
            XCTAssertEqual(error.retryAfter, 120)
        }

        mock.advanceClock(120)
        try await client.client.rotate(url)
    }
}
```

## Errors

`failNext(_:_:path:)` makes the next request (or the next one to `path`, relative to `/api/`) answer that status. Without a body it sends the server's default: `{"message": "Unauthenticated."}` for 401, `Too Many Attempts.` plus `Retry-After: 60` for 429, `Banned` for 456, `{message, errors: {}}` for 422. `failNext(200, ["error": "WARNING_LOW_BALANCE"])` reproduces the billing answer the server sends with HTTP 200. `failNextTransport(status:path:)` makes the next request fail with a non-JSON body (`.transport`, default HTTP 502).

```swift
import OnlineProxy
import XCTest

final class FailureTests: XCTestCase {
    func testMapsServerFailuresToTypedErrors() async throws {
        let mock = try MockOnlineProxy()
        let client = mock.client()

        mock.failNext(456)
        do {
            _ = try await client.client.balance()
            XCTFail("expected banned")
        } catch OnlineProxyError.banned {}

        mock.failNext(200, ["error": "WARNING_LOW_BALANCE"], path: "v1/sale/order")
        do {
            _ = try await client.sale.orderMany(period: 1, price: "2.50")
            XCTFail("expected the billing error")
        } catch let error as OnlineProxyError {
            XCTAssertEqual(error.status, 200)
            XCTAssertEqual(error.message, "WARNING_LOW_BALANCE")
        }

        mock.failNextTransport(status: 503)
        do {
            _ = try await client.client.balance()
            XCTFail("expected a transport error")
        } catch OnlineProxyError.transport {}

        let balance = try await client.client.balance() // one-shot
        XCTAssertEqual(balance.balance, "100.00")
    }
}
```

The state produces the real errors too: 401 `Unauthenticated.` without a valid token, 404 `Order not found.` for an unknown id, 422 with `errors` for invalid parameters, 400 `No proxies available to order` for a wrong price or no stock, `Low Balance` / `Insufficient funds.` when the balance is short, `Order is not on sale` / `Proxy expired.` for an expired order, 429 with `Retry-After` on the rotation cooldowns (token 120 s, order 60 s, city 180 s).

## Inspecting requests

`mock.requests` lists every request received as `MockRequest`: `method`, `path` (relative to `/api/`), `query` (`[String: [String]]`, repeated keys such as `geo_country[]` collected), `body` (`JSONValue?`), `headers` (names lowercase).

```swift
import OnlineProxy
import XCTest

final class RequestTests: XCTestCase {
    func testSendsFiltersWithBrackets() async throws {
        let mock = try MockOnlineProxy()
        _ = try await mock.client().client.tariffs(ProxyFilter(geoCountry: ["DE", "US"]))

        let request = try XCTUnwrap(mock.requests.first)
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.path, "client/v1/tariffs")
        XCTAssertEqual(request.query["geo_country[]"], ["DE", "US"])
        XCTAssertEqual(request.headers["authorization"], "Bearer mock-key")
    }
}
```

## Control API

<table>
<thead>
  <tr>
    <th>
      Member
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
        client(apiKey:lang:timeout:)
      </code>
    </td>
    
    <td>
      A normal <code>
        OnlineProxyClient
      </code>
      
       wired to the mock.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        transport
      </code>
    </td>
    
    <td>
      The mock as a <code>
        Transport
      </code>
      
      .
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        setBalance(_:)
      </code>
      
       / <code>
        balance()
      </code>
    </td>
    
    <td>
      Set (throws for a malformed amount) / read the balance, a decimal string.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        addOffer(_:)
      </code>
    </td>
    
    <td>
      Put an offer on sale.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        setStock(_:_:_:)
      </code>
    </td>
    
    <td>
      Set the stock of an offer (country, type, count); throws for an unknown one.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        advanceClock(_:)
      </code>
    </td>
    
    <td>
      Move time forward by whole seconds: cooldowns run down, orders expire.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        expire(_:)
      </code>
    </td>
    
    <td>
      The order ends now; throws for an unknown id.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        failNext(_:_:path:)
      </code>
    </td>
    
    <td>
      The next request answers that status and body.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        failNextTransport(status:path:)
      </code>
    </td>
    
    <td>
      The next request fails with a non-JSON body.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        orders()
      </code>
    </td>
    
    <td>
      Copies of the bought orders (<code>
        MockOrder
      </code>
      
      ), for assertions.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        requests
      </code>
    </td>
    
    <td>
      Log of the requests received.
    </td>
  </tr>
  
  <tr>
    <td>
      <code>
        reset()
      </code>
    </td>
    
    <td>
      Back to the initializer's state (balance, offers, clock).
    </td>
  </tr>
</tbody>
</table>

## What the mock does

- **Client API**: `filters` lists the values of offers in stock (`geo_country` arrives as an object with numeric keys when there are more than two countries, as on the server — the client normalizes it); `tariffs` gives the minimum price per period; `order` takes the exact minimum price, charges the balance and lowers the stock; `proxies` splits active and expired by the clock; `updateProxy` validates the frequencies; fingerprints work on private proxies only.
- **Sale**: `catalog`, `countries`, `pools` and `offer` are derived from the offers; `orderMany` buys at an exact pool price; `batchOrder` buys all `count` at once or answers 400; showcase purchases (`proxyId`) are not modelled (422 `The proxy_id is invalid.`); subscriptions and deferred orders are stored (deferred ones stay `new`: nothing links them to a top-up).
- **Orders**: paginated 15 per page with `links`/`meta`; `externalIp` is `192.0.2.<id mod 256>`; `vpnConfig` is a `text/plain` `config.ovpn`; `changeProtocol` switches protocol and port (at most twice); `recover` succeeds at once; `feedback` answers 201, then 200.
- **Account**: `payment` amounts are numbers, bonus `nil`; `checkBalance` uses the money balance only; `periods` `[1, 7, 14, 30]`; `fee` 30 % / `0.30`.
- Not imitated: the global rate limits (60/120 per minute), bonuses, reboot intervals of recoveries, another account's resources (403).
