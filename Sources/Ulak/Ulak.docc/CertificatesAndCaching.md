# Rotate leaf certificates and cache public responses

Configure trust at the gateway and opt individual anonymous GETs into HTTP caching.

## Prepare for a server rotation

System TLS validation is always required. With pins for the exact host, the trusted leaf must also match one of the supplied DER files byte for byte. Include the current and next certificates as resources in the app target before the server switches.

```swift
import Foundation
import Ulak
import UlakCore

func publicClient(resources: Bundle = .main) throws(UlakError) -> Ulak {
    let leaves = try CertificatePins(
        host: "api.example.com",
        names: ["current.der", "next.der"],
        bundle: resources
    )
    return try Ulak(
        baseURL: URL(string: "https://api.example.com")!,
        cacheCapacity: CacheCapacity(memory: 8_388_608, disk: 0),
        pins: [leaves]
    )
}
```

A pin group requires at least one valid resource. A missing or malformed file fails setup. Propagate that error so the app can report the configuration problem. Passing an empty `pins` array to the client deliberately selects system trust alone.

Distribute both certificates, rotate the server, then remove the old certificate in a later app release. Installed versions carrying only the old pin will fail after the switch. A renewed certificate can have different DER bytes even if the key stayed the same.

Pins apply only to the exact host. Redirects and adapted requests must stay on HTTPS with the original host, effective port, and service path segments. A request scoped to `/v1` cannot move to `/v10`. Security failures stop the request.

## Cache a public list

The default capacity is 4 MiB in memory and zero bytes on disk. The larger memory allocation above still requires a cache policy and an explicit anonymous authentication mode.

```swift
func countries(using client: any HTTPClient) async throws(UlakError) -> [String] {
    let list = Endpoint<[String]>.get("/countries")
        .auth(.none)
        .cache(.useProtocolCachePolicy)
    return try await client.send(list)
}
```

Use this only for public data. Keep identifiers and secrets out of the URL. A body, a custom header, or managed authentication bypasses this cache, including headers added by an interceptor. Ulak excludes responses with `Set-Cookie`, `private`, or `no-store`. Freshness comes from HTTP caching rules. Call `await client.clearCache()` on the concrete client to evict entries.
