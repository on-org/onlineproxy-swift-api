---
title: Changelog
description: Release notes of onlineproxy-swift-api.
navigation:
  order: 6
---

The full history is in [CHANGELOG.md](https://github.com/on-org/onlineproxy-swift-api/blob/main/CHANGELOG.md).

## 1.0.0

First release.

- One client, `OnlineProxyClient(apiKey:)`, with four sections: `client.client` (Client API), `client.sale`, `client.orders`, `client.account` — the whole buyer API.
- async/await, `Sendable` throughout, `Codable` models; money stays a decimal string.
- Typed errors by HTTP status: `OnlineProxyError` cases `.api`, `.auth`, `.banned`, `.notFound`, `.validation`, `.rateLimit` (`retryAfter`), `.transport`, `.invalidArgument`.
- Zero dependencies (`URLSession`), macOS 12, iOS 15, tvOS 15, watchOS 8 and Linux.
- `MockOnlineProxy`, an offline fake of the API for your tests — see [Testing](/testing).
