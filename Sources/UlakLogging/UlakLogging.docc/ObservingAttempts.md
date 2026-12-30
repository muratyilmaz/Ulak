# Follow a request across attempts

Correlate retries and authentication replays using the request ID in each record.

## Install the observer

Pass ``NetworkLogger`` when creating the app’s client. Its default destination is OSLog at the info level, under subsystem `Ulak` and category `Network`.

```swift
import Foundation
import Ulak
import UlakCore
import UlakLogging

func makeClient(diagnostics: Bool) throws(UlakError) -> Ulak {
    let observers: [any Observer] = diagnostics ? [NetworkLogger()] : []
    return try Ulak(
        baseURL: URL(string: "https://api.example.com")!,
        observers: observers
    )
}
```

A 503 followed by a successful retry produces two records with the same `requestID` and different `attempt` values. The duration covers one attempt. A refresh endpoint is a separate logical request. The observer sees the HTTP status before service validation, so a 200 can still lead to a business or decoding failure.

## Supply a destination

To collect the same formatted metadata elsewhere, pass a thread-safe closure. The client awaits each observer, so keep the work short.

```swift
func diagnosticsLogger(
    record: @escaping @Sendable (String) -> Void
) -> NetworkLogger {
    NetworkLogger(sink: record)
}
```

Each record contains the request ID, attempt, method, duration in seconds, and either an HTTP status or failure category. The default OSLog record is public. Keep URLs, headers, tokens, cookies, underlying errors, and body bytes out of any supplemental logging.
