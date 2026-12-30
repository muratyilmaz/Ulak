import Foundation

/// One named part of a multipart upload.
public enum Part: Sendable {
    /// A UTF-8 text field.
    case text(name: String, value: String)
    /// In-memory bytes with an optional filename and declared media type.
    case data(name: String, data: Data, filename: String? = nil, contentType: String = "application/octet-stream")
    /// A readable regular file. The filename defaults to the URL’s last path component.
    case file(name: String, url: URL, filename: String? = nil, contentType: String = "application/octet-stream")
}

/// A byte count for one attempt. Only the successful return of the transfer indicates completion.
public struct TransferProgress: Sendable {
    /// The one-based attempt number. Byte counters restart on replay.
    public let attempt: Int
    /// The bytes sent or received so far on this attempt.
    public let bytesTransferred: Int64
    /// The expected byte count, or `nil` when unknown.
    public let totalBytes: Int64?
    /// A fraction in zero through one, or `nil` without a positive total.
    public var fractionCompleted: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(bytesTransferred) / Double(totalBytes)))
    }

    /// Creates a progress sample, treating a negative total as unknown.
    public init(attempt: Int, bytesTransferred: Int64, totalBytes: Int64?) {
        self.attempt = attempt
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes.flatMap { $0 >= 0 ? $0 : nil }
    }
}

/// A file request with an allowlist of media types and optional validation before publication.
public struct DownloadEndpoint: Sendable {
    package let request: Endpoint<EmptyResponse>
    package let contentTypes: Set<String>
    package let validate: (@Sendable (URL, HTTPURLResponse) throws -> Void)?

    /// Describes the expected download.
    ///
    /// - Parameters:
    ///   - request: A request whose response will be saved to disk.
    ///   - contentTypes: Accepted MIME types without parameters, compared case-insensitively.
    ///   - validate: Inspects the temporary file and HTTP metadata. Throw to reject the download.
    public init(
        _ request: Endpoint<EmptyResponse>, contentTypes: Set<String>,
        validate: (@Sendable (URL, HTTPURLResponse) throws -> Void)? = nil
    ) {
        self.request = request
        self.contentTypes = Set(contentTypes.map { $0.lowercased() })
        self.validate = validate
    }
}
