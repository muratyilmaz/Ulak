# Working on Ulak

Use Swift 6.4 in Swift 6 language mode with strict concurrency checks. Keep support for iOS 16.4+ and macOS 13+.

## Package boundaries

- Define feature-facing contracts and values in `UlakCore`. Keep URLSession and the request pipeline in `Ulak`, the optional observer in `UlakLogging`, and test doubles in `UlakTesting`. Each of these three products depends only on `UlakCore`.
- The app creates one `Ulak` and injects it into features as `any HTTPClient`. See `Tests/FeatureFixtures` for feature examples. Keep FactoryKit registration, token persistence and logout decisions in the app. Avoid global clients and additional transport protocols.

## Session and request safety

- Keep `HTTPClient` Sendable. Isolate refresh state in the `RefreshCoordinator` actor. Concurrent requests share one refresh. Cancelling one waiter must leave the others running.
- Manage one user per client. Await `client.endSession()` before installing new credentials. Preserve generation checks across suspensions so a late refresh cannot overwrite the next user's tokens.
- Keep the 401 replay limit and retry count separate across the entire logical request. Propagate cancellation through retries and foreground transfers.
- Require system TLS trust. For pinned hosts, also match the exact host's leaf DER bytes. Stop on security errors. Recheck HTTPS, host, effective port and whole service path segments after adaptation and on redirects. A grant for `/v1` excludes `/v10`.
- Keep logging and caching off by default. Log only safe attempt metadata. Cache only explicitly anonymous public GETs without custom headers or bodies.
- Validate downloads before publishing them and preserve existing destination files.

## Verification

Run commands from the package root with Xcode selected.

```bash
swift test --filter AuthenticationTests
swift test
Scripts/build-documentation.sh
open .build/Ulak.doccarchive
```

Choose the relevant Swift Testing suite in `Tests/UlakTests` for the filter. Run the full suite on an iOS simulator to cover loopback and trust checks that sandboxed hosts may skip. The DocC script type-checks guide examples and builds all four catalogs with warnings treated as errors.
