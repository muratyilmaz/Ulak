import Foundation

/// A request payload and its encoding.
public enum RequestBody: Sendable {
    /// Stages text, data, and local files on disk with an automatically generated boundary.
    case multipart([Part])
    /// Sends bytes with a default content type of `application/octet-stream`.
    case data(Data)
    /// Encodes a model as `application/json` using the resolved encoder.
    case json(any Encodable & Sendable)
    /// Encodes a flat model as `application/x-www-form-urlencoded`.
    case form(any Encodable & Sendable)

    /// Creates a URL-encoded form with mixed literal types.
    public static func form(_ values: [String: QueryValue]) -> Self {
        .form(values as any Encodable & Sendable)
    }
}
