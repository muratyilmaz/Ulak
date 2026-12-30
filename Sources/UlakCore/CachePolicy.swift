/// Controls whether a public response can use the client’s HTTP cache.
public enum CachePolicy: Sendable {
    /// Bypasses cache reads and writes. This is the default.
    case disabled
    /// Allows HTTP caching for a GET with explicit `AuthMode.none`, no body, and no custom headers.
    case useProtocolCachePolicy
}

/// Byte limits for the client’s cache. Setting capacity alone leaves caching disabled.
public struct CacheCapacity: Sendable {
    package let memory: Int
    package let disk: Int

    /// Sets memory and disk limits, treating negative values as zero.
    public init(memory: Int, disk: Int) {
        self.memory = max(0, memory)
        self.disk = max(0, disk)
    }
}
