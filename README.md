<p align="center">
  <img src="docs/assets/ulak.png" width="128" height="128" alt="Ulak messenger swallow">
</p>

<h1 align="center">Ulak</h1>

<p align="center">
  A Swift HTTP client for iOS and macOS, built on URLSession and Swift concurrency.
</p>

<p align="center">
  <a href="https://github.com/muratyilmaz/Ulak/actions/workflows/ulak.yml"><img alt="CI" src="https://github.com/muratyilmaz/Ulak/actions/workflows/ulak.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/muratyilmaz/Ulak/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/muratyilmaz/Ulak?label=release"></a>
  <img alt="Swift 6.4" src="https://img.shields.io/badge/Swift-6.4-F05138?logo=swift&logoColor=white">
  <img alt="iOS 16.4+ and macOS 13+" src="https://img.shields.io/badge/platforms-iOS%2016.4%2B%20%7C%20macOS%2013%2B-475569">
</p>

<p align="center">
  <a href="#installation">Installation</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#usage">Usage</a> ·
  <a href="https://muratyilmaz.github.io/Ulak/documentation/">DocC</a> ·
  <a href="https://github.com/muratyilmaz/Ulak/releases/latest">Releases</a>
</p>

*Ulak* means *messenger* in Turkish. Describe a request with `Endpoint<Response>` and send it through one shared client. Features get a decoded value or a typed `UlakError`. The app owns the session, credential storage and server trust settings.

- **Requests** — Combine headers and query parameters, encode JSON and decode a different response format for each service.
- **Sessions** — Share one token refresh across concurrent requests and control which requests can be replayed.
- **Connectivity** — Observe network changes, handle offline errors and cancel work with Swift tasks.
- **Transfers** — Upload multipart data and download validated files with progress updates.

## Installation

Use a Swift 6.4 toolchain. Set the deployment target to iOS 16.4 or later, or macOS 13 or later. Ulak has no external package dependencies.

### Xcode

1. Open your project and choose **File → Add Package Dependencies**.
2. Paste the repository URL into the search field.

   ```text
   https://github.com/muratyilmaz/Ulak.git
   ```

3. Select **Up to Next Major Version** starting at **1.0.0** and click **Add Package**.
4. For a single app target, select **Ulak** and **UlakCore**. Add the optional products only where you use them.

### Swift Package Manager

In `Package.swift`, add the dependency to the package and link products to the targets that import them. This example assumes an `AppNetworking` target with sources under `Sources/AppNetworking`.

```swift
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "AppNetworking",
    platforms: [.iOS("16.4"), .macOS(.v13)],
    products: [.library(name: "AppNetworking", targets: ["AppNetworking"])],
    dependencies: [
        .package(url: "https://github.com/muratyilmaz/Ulak.git", from: "1.0.0")
    ],
    targets: [
        .target(name: "AppNetworking", dependencies: [
            .product(name: "Ulak", package: "Ulak"),
            .product(name: "UlakCore", package: "Ulak")
        ])
    ]
)
```

### Which products do I need?

| Product | Link in | What you use |
| --- | --- | --- |
| [UlakCore](https://muratyilmaz.github.io/Ulak/documentation/ulakcore/) | App and features | `HTTPClient`, `Endpoint`, `Service`, `UlakError` and policies |
| [Ulak](https://muratyilmaz.github.io/Ulak/documentation/ulak/) | App or networking target | The URLSession client, refresh coordination, certificate pinning and cache |
| [UlakLogging](https://muratyilmaz.github.io/Ulak/documentation/ulaklogging/) | App, optional | `NetworkLogger` for per-attempt diagnostics |
| [UlakTesting](https://muratyilmaz.github.io/Ulak/documentation/ulaktesting/) | Tests and previews, optional | `MockClient` and `MockConnectivity` |

## Quick start

Replace the example host with your HTTPS API. The following code expects `GET /v2/orders` to return a JSON array such as `[{"id": 42}]`. Create `OrderAPI` once at app startup and call `try await api.orders()` from an async context.

```swift
import Foundation
import Ulak
import UlakCore

struct Order: Decodable, Sendable {
    let id: Int
}

struct OrderAPI {
    let client: any HTTPClient

    init(client: any HTTPClient) {
        self.client = client
    }

    func orders(page: Int = 1) async throws(UlakError) -> [Order] {
        let request = Endpoint<[Order]>.get("/v2/orders")
            .query(["page": page, "limit": 20])
            .headers(["Accept": "application/json", "Accept-Language": "en"])
            .auth(.none)

        return try await client.send(request)
    }
}

func makeOrderAPI() throws(UlakError) -> OrderAPI {
    let client = try Ulak(baseURL: URL(string: "https://api.example.com")!)
    return OrderAPI(client: client)
}
```

In a modular app, move `Order` and `OrderAPI` into a feature that imports only `UlakCore`. Keep `makeOrderAPI()` in the app. The same feature can then use a mock in tests.

## Usage

[Protected requests](#protected-requests) · [Refresh and retry](#refresh-and-retry) · [FactoryKit](#factorykit) · [Response rules](#response-rules) · [Offline UI](#offline-ui-and-cancellation) · [Transfers](#foreground-transfers) · [Testing](#testing)

### Protected requests

Define shared rules on a `Service`. Endpoint options override service defaults, which override client defaults. Use a dictionary for multiple headers or query parameters, an `Encodable` model for structured queries, or `[URLQueryItem]` for repeated keys.

```swift
extension OrderAPI {
    static let account = Service(path: "v2", defaults: .init(auth: .required))

    func create(productID: Int, quantity: Int) async throws(UlakError) -> Order {
        let request = Endpoint<Order>.post("/orders")
            .service(Self.account)
            .body(.json(["productId": productID, "quantity": quantity]))

        return try await client.send(request)
    }
}
```

The POST expects a single order. Use `Endpoint<EmptyResponse>` when the server returns HTTP 204. A protected service needs an authenticated client. Set `.auth(.none)` on individual public routes to omit the managed bearer token.

### Refresh and retry

Supply your app’s `TokenStorage` and save the signed-in user’s credentials before calling a protected endpoint. Here the refresh route returns `access` and `refresh` strings.

```swift
func makeAuthenticatedClient(
    storage: any TokenStorage,
    pins: [CertificatePins] = []
) throws(UlakError) -> Ulak {
    let auth = Authentication(storage: storage, refreshEndpoint: { token in
        .post("/session/refresh").body(.json(["refresh": token]))
    })
    return try Ulak(
        baseURL: URL(string: "https://api.example.com")!,
        pins: pins,
        authentication: auth
    )
}
```

Concurrent eligible 401 responses share a refresh. Each eligible request can replay once after renewal. Await `client.endSession()` before installing another user's credentials.

By default, GET, HEAD and OPTIONS can retry up to twice for transient failures. Use `.retry(.never)` to disable those retries or set an explicit delay.

```swift
func orderDetails(id: Int) -> Endpoint<Order> {
    .get("/orders/\(id)")
        .service(OrderAPI.account)
        .retry(.fixed(maxRetries: 2, delay: .seconds(1)))
}
```

Writes can cause duplicate orders. Only opt into replay when the server supports deduplication. See [session management](https://muratyilmaz.github.io/Ulak/documentation/ulak/managingsessions/) for idempotency keys, expiration and refresh strategies.

### FactoryKit

If your app already uses FactoryKit, register the existing client before resolving features. Keep the concrete `Ulak` in the app for logout and cache management. The factory returns that same instance on every lookup.

```swift
import FactoryKit

extension Container {
    var httpClient: Factory<any HTTPClient> {
        self { preconditionFailure("Register the HTTP client at startup") }
    }
}

func registerHTTP(_ client: Ulak) {
    Container.shared.httpClient.register { client }
}

func resolveOrders() -> OrderAPI {
    OrderAPI(client: Container.shared.httpClient())
}
```

### Response rules

A server can reject an operation with HTTP 200. For example, a legacy service may return `{"ok":false,"code":"order_closed"}`. Validate the envelope before decoding a successful response, and map non-2xx bodies separately.

```swift
struct ServiceProblem: Decodable, Error {
    let code: String
}

struct OrderEnvelope: Decodable, Sendable {
    let ok: Bool
    let code: String?
    let data: [Order]?
}

func legacyOrders() -> Endpoint<OrderEnvelope> {
    let rules = ResponseRules(
        validate: { response in
            let result = try JSONDecoder().decode(OrderEnvelope.self, from: response.data)
            guard result.ok else { throw ServiceProblem(code: result.code ?? "unknown") }
        },
        mapError: { response in
            try? JSONDecoder().decode(ServiceProblem.self, from: response.data)
        }
    )
    let service = Service(path: "v1", defaults: .init(responseRules: rules, auth: .required))
    return .get("/orders").service(service)
}
```

A rejected 2xx response produces `.business`. A non-2xx response produces `.http`. In either case, use `error.detail(as: ServiceProblem.self)?.code` to read the mapped code. For a common return type across services, see [extracting payloads and retaining pagination](https://muratyilmaz.github.io/Ulak/documentation/ulakcore/handlingserviceresponses/).

### Offline UI and cancellation

Handle the request error in your view model. Observe connectivity separately to drive a banner while the screen is visible. A network path can be available even when the server is unreachable.

```swift
@MainActor
func load(_ api: OrderAPI, show: ([Order]) -> Void, message: (String) -> Void) async {
    do throws(UlakError) {
        show(try await api.orders())
    } catch {
        if error.isCancelled { return }
        if error.isOffline { message("Offline. Try again when connected.") }
        else if error.isTimeout { message("The request timed out.") }
        else { message("Could not load orders.") }
    }
}

@MainActor
func watch(_ client: any HTTPClient, offline: (Bool) -> Void) async {
    for await status in await client.connectivity.updates() {
        offline(status == .offline)
    }
}
```

Each subscriber gets a separate stream. In SwiftUI, call `watch` from a `.task` modifier so the system cancels observation when the screen disappears. Requests default to `.failFast`. Use `.connectivity(.waitForConnection)` to wait for a path and cancel the calling task to stop waiting.

### Certificate rotation and public caching

System TLS trust is always required. To also match the exact host's leaf certificate, bundle the current and next DER certificates and pass the result below as `pins` to `makeAuthenticatedClient`. Ship both before rotating the server certificate. Older installs without the next pin will fail after rotation. Missing or malformed files fail configuration.

```swift
func apiPins() throws(UlakError) -> [CertificatePins] {
    [try CertificatePins(host: "api.example.com", names: ["current.der", "next.der"], bundle: .main)]
}
```

Only opt in for public GETs without custom headers or bodies. Set `.auth(.none)` explicitly. URLCache follows HTTP caching directives including `no-store`. The default capacity is 4 MiB in memory with no disk cache. To change it, pass `cacheCapacity: CacheCapacity(memory: 8_388_608, disk: 0)` before `pins` in the initializer. Use `await client.clearCache()` on the concrete client to evict entries.

```swift
func countries(_ client: any HTTPClient) async throws(UlakError) -> [String] {
    try await client.send(
        Endpoint<[String]>.get("/countries").auth(.none).cache(.useProtocolCachePolicy)
    )
}
```

### Foreground transfers

```swift
func submit(
    client: any HTTPClient, id: String, front: Data, back: URL,
    update: @escaping @MainActor @Sendable (TransferProgress) -> Void
) async throws(UlakError) {
    let request = Endpoint<EmptyResponse>.post("/documents").auth(.required).body(.multipart([
        .text(name: "id", value: id),
        .data(name: "front", data: front, filename: "front.jpg", contentType: "image/jpeg"),
        .file(name: "back", url: back, contentType: "image/jpeg")
    ]))
    _ = try await client.upload(request) { progress in
        Task { @MainActor in update(progress) }
    }
}

func report(client: any HTTPClient, destination: URL) async throws(UlakError) -> URL {
    let pdf = DownloadEndpoint(.get("/report").auth(.required), contentTypes: ["application/pdf"])
    return try await client.download(pdf, to: destination)
}
```

Keep upload sources readable until the call returns. Ulak stages multipart data on disk and sets the boundary automatically. Downloads validate the response before publishing and preserve an existing destination. Add a `DownloadEndpoint` validator for file-specific checks.

Progress restarts per attempt. `fractionCompleted` is optional when the total is unknown. Mark completion only after a successful return. Cancel the enclosing task to stop a transfer. Background completion, pause and resume are outside V1.

### Testing

Link `UlakTesting` and `UlakCore` to your test target and import the feature that defines `OrderAPI`. This Swift Testing example runs without a network connection.

```swift
import Testing
import UlakTesting

@Test func loadsFirstPage() async throws {
    let mock = MockClient()
    let request = Endpoint<[Order]>.get("/v2/orders")
        .query(["page": 1, "limit": 20])
    await mock.stub(request, result: .success([Order(id: 42)]))

    let orders = try await OrderAPI(client: mock).orders()
    #expect(orders.map(\.id) == [42])
}
```

Stubs match the service path, HTTP method, endpoint path, ordered query and response type. Each match consumes one stub. See [stubbing a failure and recovery](https://muratyilmaz.github.io/Ulak/documentation/ulaktesting/stubbingrequests/) for a connectivity example.

## Documentation and development

Browse [all four modules](https://muratyilmaz.github.io/Ulak/documentation/) or download [the 1.0.0 DocC archive](https://github.com/muratyilmaz/Ulak/releases/download/1.0.0/Ulak.doccarchive.zip) and open it in Xcode. See [logging attempts](https://muratyilmaz.github.io/Ulak/documentation/ulaklogging/observingattempts/) to enable diagnostics without logging request bodies.

Run `swift test` from the package root. Sandboxed hosts may skip loopback and system trust tests. Run `Scripts/test-ios.sh` with an iPhone simulator installed for the full suite.

### Build documentation locally

With Xcode selected and Swift 6.4 available, run these commands from the package root.

```bash
Scripts/build-documentation.sh
open .build/Ulak.doccarchive
```

The script builds the package, type-checks the Swift examples in each DocC guide, and compiles the four catalogs with warnings treated as errors. It merges the products into one local archive without fetching a documentation plugin. The merged archive has a JSON navigator for all four modules. For a native Xcode index, open an individual product archive such as `.build/UlakDocCModules/UlakCore.doccarchive`.

Start with [sharing a client](Sources/Ulak/Ulak.docc/SharingAClient.md), [handling service responses](Sources/UlakCore/UlakCore.docc/HandlingServiceResponses.md), [observing attempts](Sources/UlakLogging/UlakLogging.docc/ObservingAttempts.md), or [stubbing requests](Sources/UlakTesting/UlakTesting.docc/StubbingRequests.md).

### Publishing

[GitHub Actions](https://github.com/muratyilmaz/Ulak/actions/workflows/ulak.yml) tests pull requests and changes to `main`. After a successful run on `main`, it deploys the generated DocC site to public GitHub Pages. Keep private examples and credentials out of documentation.

To publish a new release, update `VERSION` and add release notes in `Releases/<version>.md` in the same change. The workflow attaches `Ulak.doccarchive.zip` to the release and skips versions that already have a release.
