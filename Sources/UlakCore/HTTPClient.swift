import Foundation

/// The asynchronous HTTP operations a feature can receive through dependency injection.
///
/// Each call throws `UlakError`. Cancel the calling task to stop its work.
public protocol HTTPClient: Sendable {
    /// Writes a validated file to an unused local URL and reports progress per attempt.
    func download(
        _ endpoint: DownloadEndpoint, to destination: URL, progress: (@Sendable (TransferProgress) -> Void)?
    ) async throws(UlakError) -> URL
    /// Sends a body, reports progress when requested, and decodes the response as `R`.
    func upload<R>(
        _ endpoint: Endpoint<R>, progress: (@Sendable (TransferProgress) -> Void)?
    ) async throws(UlakError) -> R
    /// The path monitor shared by this client’s callers.
    var connectivity: any ConnectivityMonitoring { get }
    /// Executes a typed request and returns its decoded result.
    func send<R>(_ endpoint: Endpoint<R>) async throws(UlakError) -> R
}

/// Convenience overloads for callers that do not need progress updates.
public extension HTTPClient {
    /// Downloads to a new file without progress callbacks.
    func download(_ endpoint: DownloadEndpoint, to destination: URL) async throws(UlakError) -> URL {
        try await download(endpoint, to: destination, progress: nil)
    }

    /// Uploads the body and decodes its response without progress callbacks.
    func upload<R>(_ endpoint: Endpoint<R>) async throws(UlakError) -> R {
        try await upload(endpoint, progress: nil)
    }
}

/// The result type for a successful 204 or empty response body.
public struct EmptyResponse: Decodable, Sendable, Equatable {
    /// Creates an empty result for a stub or a bodyless response.
    public init() {}
}
