import Foundation

/// Metadata for a single attempt before final response transformation and decoding.
public struct RequestEvent: Sendable {
    /// The raw result used to decide whether to try again.
    public enum Outcome: Sendable, Equatable {
        /// The HTTP status, including non-success codes and intermediate 401s.
        case status(Int)
        /// A failure category without the underlying error or response bytes.
        case failure(UlakError.Kind)
    }

    /// An identifier shared across attempts of one logical request.
    public let requestID: UUID
    /// The attempt number, beginning at one and including 401 replays.
    public let attempt: Int
    /// The method used for this attempt when known.
    public let method: HTTPMethod
    /// Elapsed time for this attempt, excluding subsequent backoff.
    public let duration: Duration
    /// The status or failure recorded before retry decisions.
    public let outcome: Outcome

    package init(requestID: UUID, attempt: Int, method: HTTPMethod, duration: Duration, outcome: Outcome) {
        self.requestID = requestID
        self.attempt = attempt
        self.method = method
        self.duration = duration
        self.outcome = outcome
    }
}

/// Adapts a request after managed authorization and before final target checks.
public protocol RequestInterceptor: Sendable {
    /// Returns the request to pass to the next interceptor. Keep the method, URL, and body stable across replays.
    func adapt(_ request: URLRequest) async throws -> URLRequest
}

/// Transforms the final in-memory response before service validation and decoding.
public protocol ResponseInterceptor: Sendable {
    /// Returns replacement bytes without changing the status or headers.
    func transform(_ response: HTTPResponse) async throws -> Data
}

/// Receives attempt metadata without modifying requests or responses.
public protocol Observer: Sendable {
    /// Handles one attempt. Return promptly because the pipeline awaits observers in order.
    func receive(_ event: RequestEvent) async
}

/// Wraps an asynchronous request adaptation closure.
public struct ClosureRequestInterceptor: RequestInterceptor {
    private let handler: @Sendable (URLRequest) async throws -> URLRequest

    /// Creates an interceptor that invokes the closure for each attempt.
    public init(_ adapt: @escaping @Sendable (URLRequest) async throws -> URLRequest) {
        handler = adapt
    }

    /// Passes the request to the registered closure and returns its replacement.
    public func adapt(_ request: URLRequest) async throws -> URLRequest {
        try await handler(request)
    }
}

/// Wraps an asynchronous transformation of response bytes.
public struct ClosureResponseInterceptor: ResponseInterceptor {
    private let handler: @Sendable (HTTPResponse) async throws -> Data

    /// Creates an interceptor that receives the final in-memory response.
    public init(_ transform: @escaping @Sendable (HTTPResponse) async throws -> Data) {
        handler = transform
    }

    /// Applies the registered transformation and returns its bytes.
    public func transform(_ response: HTTPResponse) async throws -> Data {
        try await handler(response)
    }
}

/// Forwards attempt metadata to an asynchronous closure.
public struct ClosureObserver: Observer {
    private let handler: @Sendable (RequestEvent) async -> Void

    /// Creates an observer with a handler for each attempt.
    public init(_ receive: @escaping @Sendable (RequestEvent) async -> Void) {
        handler = receive
    }

    /// Waits for the handler to finish processing this event.
    public func receive(_ event: RequestEvent) async {
        await handler(event)
    }
}
