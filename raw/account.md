# Account

> Money and bonus balances, purchase check, rental periods and the service fee — client.account.

All methods can throw `.auth`, `.banned`, `.rateLimit` and `.transport`.

## payment

Money and bonus balances.

```swift
func payment() async throws -> Balances
```

`Balances`: `payment: Payment?`, `bonus: Bonus?`. `Payment`: `id, idUser, spent, incomeUsd, incomeNow, createdAt, updatedAt, balance` — the amounts are JSON **numbers** here, unlike everywhere else, and arrive as `Decimal`. `Bonus`: `id, userId, balance, createdAt, updatedAt` with `balance` a `Money` string; `nil` until the first bonus. For the money balance as a string use [`client.balance()`](/client#balance).

```swift
let balances = try await client.account.payment()
print(balances.payment?.balance ?? 0, balances.bonus?.balance ?? "0.00")
```

## checkBalance

Whether the balances cover `count` proxies at `price` each, and how the payment would be split (bonus balance first).

```swift
func checkBalance(price: Money, count: Int) async throws -> BalanceCheck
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
        price
      </code>
    </td>
    
    <td>
      <code>
        Money
      </code>
    </td>
    
    <td>
      Price of one proxy, USD.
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

`BalanceCheck`: `enough, lack, bonusUsage, bonusLeft, bonusCredit, balanceUsage, balanceLeft`, amounts as `Money` strings.

```swift
let check = try await client.account.checkBalance(price: "2.50", count: 3)
if !check.enough { print("top up \(check.lack) USD") }
```

Errors: `.validation`, `.api` with `status` 200 for a billing error (`Payment not found!`).

## periods

Rental periods in days. Deprecated by the server: prefer [`sale.pools()`](/sale#pools).

```swift
func periods() async throws -> [Int]
```

```swift
let periods = try await client.account.periods() // [1, 7, 14, 30]
```

## fee

The service fee included in catalog prices: `percent` of the price, at least `min`. Purchases below `min` are refused.

```swift
func fee() async throws -> Fee
```

`Fee`: `percent: Decimal`, `min: Money`.

```swift
let fee = try await client.account.fee()
print("\(fee.percent) %, at least \(fee.min) USD")
```
