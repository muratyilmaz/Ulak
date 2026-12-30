import Foundation

/// The typed failure returned by Ulak. Use `kind` to choose recovery and `detail(as:)` for service-specific context.
public struct UlakError: Error {
    /// Distinguishes a malformed request from a missing test stub.
    public enum RequestFailure: Sendable { case invalidRequest, missingStub }

    /// The stage or condition that caused a request to fail.
    public enum Kind: Equatable, Sendable {
        /// Required credentials are unavailable or the session has expired.
        case authentication
        /// The task or its session was cancelled.
        case cancelled
        /// URLSession reported a network connection problem.
        case connectivity(ConnectivityFailure)
        /// The request is invalid or no matching stub is available.
        case request(RequestFailure)
        /// The query or request body could not be prepared.
        case encoding
        /// The transport failed outside the recognized connection and security categories.
        case transport
        /// The destination, redirect, TLS trust, or pin configuration failed validation.
        case security
        /// The transport returned a response without HTTP metadata.
        case nonHTTPResponse
        /// The response could not be unwrapped or decoded as the expected result.
        case decoding
        /// A service rule rejected the response or a download returned unexpected JSON.
        case business
        /// A file operation failed or the download did not meet its file requirements.
        case file
        /// The final in-memory response had a status outside 200 through 299.
        case http

        /// A shorthand for `request(.invalidRequest)`.
        public static let invalidRequest = Self.request(.invalidRequest)
        /// An alias for the HTTP failure category.
        public static let httpStatus = Self.http
    }

    /// The failure category to use for control flow.
    public let kind: Kind
    /// The HTTP status when available, including 2xx for some validation failures.
    public let statusCode: Int?
    /// Available response bytes, which may be sensitive or truncated for downloads.
    public let responseData: Data?
    /// The original failure or a service-specific error supplied by the app.
    public let underlyingError: (any Error)?

    /// Whether the request failed because there was no internet connection.
    public var isOffline: Bool { kind == .connectivity(.noInternet) }
    /// Whether the connection timed out.
    public var isTimeout: Bool { kind == .connectivity(.timeout) }
    /// Whether the failure represents cancellation.
    public var isCancelled: Bool { kind == .cancelled }
    /// Whether the failure occurred during response decoding.
    public var isDecodingFailure: Bool { kind == .decoding }

    /// Returns the underlying error if it has the requested type.
    public func detail<E: Error>(as type: E.Type) -> E? {
        underlyingError as? E
    }

    /// Creates a typed failure with optional HTTP context and an underlying cause.
    public init(
        _ kind: Kind,
        statusCode: Int? = nil,
        responseData: Data? = nil,
        underlyingError: (any Error)? = nil
    ) {
        self.kind = kind
        self.statusCode = statusCode
        self.responseData = responseData
        self.underlyingError = underlyingError
    }
}
