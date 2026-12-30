# Manage sign-in, refresh, and retries

Keep one user session per client and let simultaneous requests share a credential renewal.

## Connect the token store

Supply an app-owned `TokenStorage` implementation that can load, replace, and clear credentials. In this example the refresh route accepts a JSON refresh token and returns `access` and `refresh` strings plus an optional ISO 8601 `expiresAt`. This server reserves HTTP 400 with `code` equal to `invalid_grant` for a rejected refresh credential.

```swift
import Foundation
import Ulak
import UlakCore

private struct Rejection: Decodable, Error {
    let code: String
}

func makeClient(
    storage: any TokenStorage,
    showSignIn: @escaping @MainActor @Sendable () -> Void
) throws(UlakError) -> Ulak {
    let auth = Authentication(
        storage: storage,
        refreshEndpoint: { secret in
            .post("/session/refresh")
            .body(.json(["refresh": secret]))
            .decoder {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                return decoder
            }
            .responseRules(ResponseRules(mapError: { response in
                try? JSONDecoder().decode(Rejection.self, from: response.data)
            }))
        },
        isInvalidCredential: { cause in
            guard let failure = cause as? UlakError,
                  failure.statusCode == 400 else { return false }
            return failure.detail(as: Rejection.self)?.code == "invalid_grant"
        },
        onSessionExpired: { await showSignIn() }
    )
    return try Ulak(
        baseURL: URL(string: "https://api.example.com")!,
        defaults: .init(authStrategy: .hybrid(threshold: .seconds(60))),
        authentication: auth
    )
}
```

The refresh route bypasses managed token attachment and caching. It still passes through the client’s interceptors and trust checks. To adapt a different token format, supply the `refresh` closure or an `Authenticator` instead. Return the new tokens to Ulak so it can coordinate the storage write.

Save credentials on sign-in before sending protected requests. On logout, await `client.endSession()` before writing a new user’s credentials. This cancels managed work, clears credentials and cache, and prevents a late refresh from saving stale tokens. The expiration callback handles definitive credential rejection. A connectivity failure leaves sign-in decisions with the app.

## Choose when to replay

An authenticated service must opt in on the service or endpoint. The default reactive strategy can replay an eligible request once after a 401 when it used a managed token. Proactive renewal uses a known expiration time. The hybrid example also handles a 401 when no expiration is known.

Automatic retries cover GET, HEAD, and OPTIONS, with at most two extra attempts for timeout, connection loss, or HTTP 408, 429, 500, 502, 503, and 504. A valid `Retry-After` sets the minimum delay. A 401 replay has its own limit and never resets the retry count.

Only enable write replay when the server deduplicates the operation. Generate an ID once per logical operation and reuse it on each attempt.

```swift
func saveFavorite(_ title: String, operationID: UUID, client: any HTTPClient)
    async throws(UlakError) {
    let endpoint = Endpoint<EmptyResponse>.post("/favorites")
        .service(Service(path: "v2", defaults: .init(auth: .required)))
        .body(.json(["title": title]))
        .idempotencyKey(operationID.uuidString)
        .allowReplay(true)
        .retry(.fixed(maxRetries: 1, delay: .seconds(2)))
    _ = try await client.send(endpoint)
}
```

Omit replay permission for a write with uncertain side effects. Choosing `.retry(.never)` disables transient retries independently of authentication recovery.
