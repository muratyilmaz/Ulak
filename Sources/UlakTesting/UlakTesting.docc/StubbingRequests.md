# Stub a failure followed by recovery

Exercise a feature through its HTTPClient dependency without contacting a server.

## Plan the sequence

Each matching call consumes one stub in registration order. A path status is just a UI hint, so queue the request error separately. This example simulates a user trying again after connectivity returns.

```swift
import UlakCore
import UlakTesting

struct Catalog {
    let client: any HTTPClient
    static let titles = Endpoint<[String]>.get("/titles").query("page", 1)

    func load() async throws(UlakError) -> [String] {
        try await client.send(Self.titles)
    }
}

func checkRecovery() async throws(UlakError) {
    let path = MockConnectivity(.offline)
    let mock = MockClient(connectivity: path)
    let catalog = Catalog(client: mock)
    await mock.stub(Catalog.titles, result: .failure(UlakError(.connectivity(.noInternet))))
    await mock.stub(Catalog.titles, result: .success(["Istanbul"]))

    do throws(UlakError) {
        _ = try await catalog.load()
        assertionFailure("Expected the first call to fail")
    } catch {
        assert(error.isOffline)
    }
    await path.set(.online)
    let recovered = try await catalog.load()
    assert(recovered == ["Istanbul"])
}
```

Matching uses the service path, method, endpoint path, ordered query items, and result type. Calls with different bodies or headers can share a queue. A third call here would throw `.request(.missingStub)`. Pass `delay` to a stub to test cancellation while waiting for its result.

## Preview a downloaded file

Register a local fixture and provide a fresh destination in an existing directory. The mock copies the fixture and preserves the source.

```swift
import Foundation

func previewFile(fixture: URL, destination: URL) async throws(UlakError) -> URL {
    let mock = MockClient()
    let report = DownloadEndpoint(.get("/report"), contentTypes: ["application/pdf"])
    await mock.stubDownload(report, file: fixture)
    return try await mock.download(report, to: destination)
}
```

Use the real client in integration tests for HTTP validation, automatic retries, credential renewal, trust checks, and file-type rejection. A mock returns your chosen result directly.
