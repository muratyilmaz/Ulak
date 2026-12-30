import Foundation

/// The HTTP metadata and bytes available to interceptors and service rules.
public struct HTTPResponse: Sendable {
    /// The server’s original HTTP status code.
    public let status: Int
    /// Response header fields as supplied by Foundation.
    public let headers: [String: String]
    /// The response bytes at the current stage of processing.
    public let data: Data

    /// Combines a status, headers, and body for response processing or testing.
    public init(status: Int, headers: [String: String], data: Data) {
        self.status = status
        self.headers = headers
        self.data = data
    }

    package func replacingData(_ data: Data) -> Self {
        Self(status: status, headers: headers, data: data)
    }
}

/// Service-specific processing for an HTTP response.
///
/// Validation runs before payload extraction. A full-envelope request still runs validation.
public struct ResponseRules: Sendable {
    package let validate: @Sendable (HTTPResponse) throws -> Void
    package let payload: @Sendable (Data) throws -> Data
    private let errorMapper: @Sendable (HTTPResponse) -> (any Error)?

    /// Configures processing for success and error responses.
    ///
    /// - Parameters:
    ///   - validate: Checks a 2xx response. Throw a domain error to report a business failure.
    ///   - payload: Extracts the bytes to decode, such as a nested JSON object.
    ///   - mapError: Returns a typed cause for a failed HTTP response or rejected download, if available.
    public init(
        validate: @escaping @Sendable (HTTPResponse) throws -> Void = { _ in },
        payload: @escaping @Sendable (Data) throws -> Data = { $0 },
        mapError: @escaping @Sendable (HTTPResponse) -> (any Error)? = { _ in nil }
    ) {
        self.validate = validate
        self.payload = payload
        self.errorMapper = mapError
    }

    /// Applies the error mapper without decoding a success payload.
    public func mapError(_ response: HTTPResponse) -> (any Error)? {
        errorMapper(response)
    }
}
