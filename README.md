# Ulak

Ulak is a Swift HTTP client built on URLSession. Its name comes from the Turkish word for a messenger.

[Browse the DocC guides and API reference](https://muratyilmaz.github.io/Ulak/documentation/) · [Download the latest release](https://github.com/muratyilmaz/Ulak/releases/latest)

Add this repository in Xcode under **File → Add Package Dependencies**. Use Swift 6.4 with iOS 16.4+ or macOS 13+. Link `UlakCore` in feature targets and both `Ulak` and `UlakCore` in the app. `UlakLogging` provides an optional `NetworkLogger` observer. `UlakTesting` provides `MockClient` and `MockConnectivity` for tests and previews. Logging and caching are off by default.

## A feature request

A repository takes an `any HTTPClient`. The endpoint declares the response type and can override service and client defaults. This example requests `/modern/orders?page=1` and expects a JSON array.

```swift
import UlakCore

struct Order: Decodable, Sendable { let id: Int }

struct OrdersRepository {
    let client: any HTTPClient

    func orders() async throws(UlakError) -> [Order] {
        let service = Service(path: "modern", defaults: .init(auth: .required))
        return try await client.send(
            Endpoint<[Order]>.get("/orders").service(service).query("page", 1)
        )
    }
}
```

Each authenticated service must explicitly allow credentials on the service or endpoint. Redirects must stay on HTTPS within the original host, effective port and service path. See the [two-feature test](Tests/UlakTests/FeatureIntegrationTests.swift) for a legacy envelope, a plain array, shared refresh and an independent preview.

## One app registration

If the app uses FactoryKit, add FactoryKit to the app separately. At startup, supply the app's `TokenStorage`, validate the configuration once and register the resulting client before resolving features.

```swift
import FactoryKit
import Foundation
import Ulak
import UlakCore

extension Container {
    var httpClient: Factory<any HTTPClient> {
        self { preconditionFailure("Call configureHTTP before resolving features") }
    }
}

func configureHTTP(storage: any TokenStorage, pins: [CertificatePins] = []) throws(UlakError) -> Ulak {
    let auth = Authentication(storage: storage, refreshEndpoint: { token in
        .post("/refresh").body(.json(["refresh": token]))
    })
    let client = try Ulak(
        baseURL: URL(string: "https://api.example.com")!,
        pins: pins, authentication: auth
    )
    Container.shared.httpClient.register { client }
    return client
}
```

Inject `OrdersRepository(client: Container.shared.httpClient())`. Keep the concrete client in the app for session management. A client manages one user at a time. The app owns token persistence and logout decisions. Await `client.endSession()` before installing another user's credentials. Concurrent eligible 401s share one refresh. The example refresh response must decode as `Tokens` with `access` and `refresh` strings.

## Offline and cancellation

The default is `.failFast`. Treat connectivity updates as UI hints and handle the actual request error. An endpoint can opt into `.connectivity(.waitForConnection)`. Cancel the enclosing task to stop waiting.

```swift
@MainActor
func load(_ repository: OrdersRepository, show: ([Order]) -> Void, message: (String) -> Void) async {
    do {
        show(try await repository.orders())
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

Each subscriber gets a separate stream. Cancel the screen's watch task when the screen disappears.

## Certificate rotation and public caching

System TLS trust is always required. To also match the exact host's leaf certificate, bundle the current and next DER certificates and pass the result below as `pins` to `configureHTTP`. Ship both before rotating the server certificate. Older installs without the next pin will fail after rotation. Missing or malformed files fail configuration.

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

## Foreground transfers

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

Run `swift test` from the package root. Sandboxed hosts may skip loopback and system trust tests. Run `Scripts/test-ios.sh` with an iPhone simulator installed for the full suite.

## Xcode documentation

With Xcode selected and Swift 6.4 available, run these commands from the package root.

```bash
Scripts/build-documentation.sh
open .build/Ulak.doccarchive
```

The script builds the package, type-checks the Swift examples in each DocC guide, and compiles the four catalogs with warnings treated as errors. It merges the products into one local archive without fetching a documentation plugin. The merged archive has a JSON navigator for all four modules. For a native Xcode index, open an individual product archive such as `.build/UlakDocCModules/UlakCore.doccarchive`.

Start with [sharing a client](Sources/Ulak/Ulak.docc/SharingAClient.md), [handling service responses](Sources/UlakCore/UlakCore.docc/HandlingServiceResponses.md), [observing attempts](Sources/UlakLogging/UlakLogging.docc/ObservingAttempts.md), or [stubbing requests](Sources/UlakTesting/UlakTesting.docc/StubbingRequests.md).

## Publishing

[GitHub Actions](https://github.com/muratyilmaz/Ulak/actions/workflows/ulak.yml) tests pull requests and changes to `main`. After a successful run on `main`, it deploys the generated DocC site to public GitHub Pages. Keep private examples and credentials out of documentation.

To publish a new release, update `VERSION` and add release notes in `Releases/<version>.md` in the same change. The workflow attaches `Ulak.doccarchive.zip` to the release and skips versions that already have a release.
