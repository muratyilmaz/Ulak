/// Details a custom policy can use to delay or stop an eligible retry.
public struct RetryContext: Sendable {
    /// The HTTP verb after request adaptation.
    public let method: HTTPMethod
    /// The transient status or connection failure for the last attempt.
    public let outcome: RequestEvent.Outcome
    /// The number of transient retries already used, excluding a replay after refresh.
    public let retryCount: Int
    /// The raw `Retry-After` header, if supplied by the server.
    public let retryAfter: String?

    package init(method: HTTPMethod, outcome: RequestEvent.Outcome, retryCount: Int, retryAfter: String?) {
        self.method = method
        self.outcome = outcome
        self.retryCount = retryCount
        self.retryAfter = retryAfter
    }
}

/// Limits retries for timeouts, connection loss, and HTTP 408, 429, 500, 502, 503, or 504.
///
/// A valid `Retry-After` sets the minimum wait. A 401 replay has a separate budget.
public enum RetryPolicy: Sendable {
    /// Allows up to two retries with jitter for GET, HEAD, and OPTIONS.
    case automatic
    /// Disables transient retries while leaving authentication recovery independent.
    case never
    /// Waits the given interval before each eligible retry, subject to the server’s minimum.
    case fixed(maxRetries: Int, delay: Duration)
    /// Scales the initial delay by the multiplier for each subsequent retry.
    case exponentialBackoff(maxRetries: Int, initialDelay: Duration, multiplier: Double)
    /// Computes a delay for each eligible retry. Return `nil` to stop.
    case custom(maxRetries: Int, @Sendable (RetryContext) -> Duration?)
}
