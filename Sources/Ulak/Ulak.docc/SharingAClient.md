# Share one client across features

Create the client at startup, then pass the same HTTPClient value into each repository.

## Define a feature

Link UlakCore in the feature target. Describe the expected response in the endpoint’s generic argument. For a GET returning a JSON array of titles, the compiler can check both the endpoint and the repository’s return type.

```swift
import UlakCore

struct Catalog {
    let client: any HTTPClient

    func titles(page: Int) async throws(UlakError) -> [String] {
        let request = Endpoint<[String]>.get("/titles")
            .service(Service(path: "v2"))
            .query(["page": page, "limit": 20])
            .auth(.none)
        return try await client.send(request)
    }
}
```

## Wire the app

Link Ulak and UlakCore in the app target. Keep the concrete client for session changes and cache eviction. Inject it into each feature at construction time. This example assumes `Catalog` is visible to the app.

```swift
import Foundation
import Ulak
import UlakCore

struct AppServices {
    let client: Ulak
    let catalog: Catalog

    init() throws(UlakError) {
        let gateway = URL(string: "https://api.example.com")!
        let client = try Ulak(baseURL: gateway, defaults: .init(timeout: 15))
        self.client = client
        self.catalog = Catalog(client: client)
    }
}
```

The first page uses `/v2/titles?limit=20&page=1`. The client appends the service and endpoint paths to the base URL. Use query modifiers for parameters so Foundation can encode them separately.

If the app uses FactoryKit, register the existing instance as `any HTTPClient` once before resolving repositories. Keep the container and its dependency in the app. A factory that builds a fresh client on each lookup would create separate refresh coordinators and caches.

See <doc:ManagingSessions> to add credentials and <doc:CertificatesAndCaching> for host-specific settings.
