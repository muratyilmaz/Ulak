# Handle plain JSON, envelopes, and typed errors

Give each service its own response rules so repositories can work with the same model.

## Start with the response shape

Suppose `/v2/orders` returns an array directly. The legacy `/v1/orders` route wraps the array in a `data` field and includes a `success` flag. An HTTP 200 with `success` set to `false` signals a business failure. Non-2xx errors have a top-level `code`.

```swift
import Foundation
import UlakCore

struct Order: Codable, Sendable {
    let id: Int
}

struct Problem: Decodable, Error {
    let code: String
}

struct Page: Decodable, Sendable {
    let data: [Order]
    let next: Int?
}

private struct Outcome: Decodable {
    let success: Bool
    let code: String?
}

enum Orders {
    static let modern = Service(path: "v2", defaults: .init(auth: .required))

    static let legacy = Service(path: "v1", defaults: .init(
        responseRules: ResponseRules(
            validate: { response in
                let value = try JSONDecoder().decode(Outcome.self, from: response.data)
                guard value.success else {
                    throw Problem(code: value.code ?? "unknown")
                }
            },
            payload: { bytes in
                let page = try JSONDecoder().decode(Page.self, from: bytes)
                return try JSONEncoder().encode(page.data)
            },
            mapError: { response in
                try? JSONDecoder().decode(Problem.self, from: response.data)
            }
        ),
        auth: .required
    ))

    static func list(using service: Service) -> Endpoint<[Order]> {
        .get("/orders").service(service)
    }

    static func page(_ number: Int) -> Endpoint<Page> {
        .get("/orders").service(legacy).query("page", .int(number)).fullEnvelope()
    }
}
```

Both `Orders.list(using: Orders.modern)` and `Orders.list(using: Orders.legacy)` yield an `Endpoint<[Order]>`. The payload closure above is specific to orders. For several payload types, define extraction that works across those types or override `responseRules` on individual endpoints.

For a page with metadata, `fullEnvelope()` keeps validation and skips extraction. Decoding the whole page directly also avoids encoding and decoding the inner array again.

## Handle the final failure

Retry and refresh decisions use the raw HTTP outcome before the service rules run. A failed HTTP response stays an HTTP failure even if `mapError` returns `nil`. On a 2xx response, a domain error thrown during validation produces a business failure. A `DecodingError` from validation, malformed payload, or incompatible result model produces a decoding failure.

```swift
func loadOrders(
    client: any HTTPClient, legacy: Bool
) async -> Result<[Order], UlakError> {
    do throws(UlakError) {
        let service = legacy ? Orders.legacy : Orders.modern
        return .success(try await client.send(Orders.list(using: service)))
    } catch {
        return .failure(error)
    }
}

func message(for error: UlakError) -> String? {
    if error.isCancelled { return nil }
    if error.detail(as: Problem.self)?.code == "orders_locked" {
        return "Your orders are temporarily locked."
    }
    switch error.kind {
    case .http where error.statusCode == 503:
        return "Orders are unavailable. Try again later."
    case .decoding:
        return "We couldn’t read your orders."
    default:
        return "Couldn’t load orders."
    }
}
```

The typed `catch` receives ``UlakError`` directly. Use `detail(as:)` for your own error type and keep raw response bytes out of logs and user-facing messages.
