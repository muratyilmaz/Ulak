/// The last observed network path. It starts as `unknown` and can change between `offline` and `online`.
public enum ConnectivityStatus: Sendable {
    /// The path is unmeasured, unavailable, or available, respectively.
    case unknown, offline, online
}

/// Controls URLSession behavior when a connection cannot be established immediately.
public enum ConnectivityPolicy: Sendable {
    /// Use `failFast` for an immediate error or `waitForConnection` to let URLSession wait for a suitable path.
    case failFast, waitForConnection
}

/// The connection problem reported by a request, independent of the path monitor.
public enum ConnectivityFailure: Sendable {
    /// Distinguishes an offline device, a timeout, a dropped connection, and an unreachable host.
    case noInternet, timeout, connectionLost, hostUnreachable
}

/// Provides network path hints for UI updates. A reachable path cannot guarantee request success.
public protocol ConnectivityMonitoring: Sendable {
    /// The most recent path observation.
    var currentStatus: ConnectivityStatus { get async }
    /// Returns an independent stream of the current status and subsequent changes.
    func updates() async -> AsyncStream<ConnectivityStatus>
}
