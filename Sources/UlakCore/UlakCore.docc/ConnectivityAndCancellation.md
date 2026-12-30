# Show connectivity and cancel screen work

Observe network changes for UI hints, and handle the actual outcome of each request separately.

## Bind work to a screen

This example keeps one task for a banner and one for a user-initiated request. Call `appear()` on presentation and `disappear()` on dismissal. A late result from a cancelled task cannot replace new screen state.

```swift
import UlakCore

@MainActor
final class CatalogScreen {
    let client: any HTTPClient
    var offline = false
    var titles: [String] = []
    var message: String?
    private var monitor: Task<Void, Never>?
    private var request: Task<Void, Never>?

    init(client: any HTTPClient) {
        self.client = client
    }

    func appear() {
        monitor?.cancel()
        monitor = Task { [weak self, client] in
            for await status in await client.connectivity.updates() {
                guard !Task.isCancelled else { return }
                self?.offline = status == .offline
            }
        }
        reload()
    }

    func reload() {
        request?.cancel()
        message = nil
        request = Task { [weak self, client] in
            let endpoint = Endpoint<[String]>.get("/titles")
                .connectivity(.failFast)
            do throws(UlakError) {
                let values = try await client.send(endpoint)
                guard !Task.isCancelled else { return }
                self?.titles = values
            } catch {
                guard !Task.isCancelled, !error.isCancelled else { return }
                if error.isOffline { self?.message = "Check your connection." }
                else if error.isTimeout { self?.message = "The request timed out." }
                else { self?.message = "Couldn’t load titles." }
            }
        }
    }

    func disappear() {
        request?.cancel()
        monitor?.cancel()
    }
}
```

Each subscription receives its own stream of the current state and updates. The initial value can be `.unknown`. One screen can stop listening while others continue. A reported `.online` path does not guarantee that the server will answer.

## Choose how long to wait

The default `.failFast` lets a screen react to a missing connection. For work that can wait for connectivity, replace it with `.waitForConnection`. Cancel that same task when the user leaves. Cancellation also interrupts a retry delay or the caller’s wait for a shared refresh. Other callers can continue waiting for that refresh.
