import Foundation
import UlakCore

/// A URLSession client that shares connectivity, credential renewal, and a private cache across features.
public final class Ulak: HTTPClient {
    /// The shared path monitor. Each subscriber can cancel its own updates independently.
    public let connectivity: any ConnectivityMonitoring
    var sessions: Sessions { pipeline.sessions }
    private let pipeline: Pipeline

    /// Creates a client for a single HTTPS gateway and user session.
    ///
    /// - Parameters:
    ///   - baseURL: The HTTPS origin and optional path prefix for all services.
    ///   - defaults: Request settings inherited by services and endpoints.
    ///   - cacheCapacity: Cache limits in bytes. Caching still requires explicit opt-in.
    ///   - pins: Optional exact-host leaf certificates checked after system trust.
    ///   - requestInterceptors: Ordered adapters invoked on each attempt.
    ///   - responseInterceptors: Ordered transformations for the final in-memory response.
    ///   - observers: Consumers of attempt metadata. The default is silent.
    ///   - authentication: Token storage and renewal for the active user.
    /// - Throws: A request or security error if the base URL is invalid.
    public convenience init(
        baseURL: URL,
        defaults: RequestOptions = .init(),
        cacheCapacity: CacheCapacity = .init(memory: 4_194_304, disk: 0),
        pins: [CertificatePins] = [],
        requestInterceptors: [any RequestInterceptor] = [],
        responseInterceptors: [any ResponseInterceptor] = [],
        observers: [any Observer] = [],
        authentication: Authentication? = nil
    ) throws(UlakError) {
        try self.init(
            baseURL: baseURL,
            defaults: defaults,
            cacheCapacity: cacheCapacity,
            pins: pins,
            requestInterceptors: requestInterceptors,
            responseInterceptors: responseInterceptors,
            observers: observers,
            authentication: authentication,
            protocolClass: nil
        )
    }

    package init(
        baseURL: URL,
        defaults: RequestOptions = .init(),
        cacheCapacity: CacheCapacity = .init(memory: 4_194_304, disk: 0),
        pins: [CertificatePins] = [],
        requestInterceptors: [any RequestInterceptor] = [],
        responseInterceptors: [any ResponseInterceptor] = [],
        observers: [any Observer] = [],
        authentication: Authentication? = nil,
        protocolClass: URLProtocol.Type?,
        connectivity: (any ConnectivityMonitoring)? = nil
    ) throws(UlakError) {
        guard baseURL.scheme?.lowercased() == "https", baseURL.host?.isEmpty == false else {
            throw UlakError(.invalidRequest)
        }
        _ = try TargetScope(baseURL: baseURL, service: nil)
        self.connectivity = connectivity ?? ConnectivityMonitor()
        pipeline = Pipeline(
            builder: RequestBuilder(baseURL: baseURL, defaults: defaults),
            sessions: Sessions(protocolClass: protocolClass, cacheCapacity: cacheCapacity),
            pins: pins,
            requestInterceptors: requestInterceptors,
            responseInterceptors: responseInterceptors,
            observers: observers
        ).authenticating(authentication)
    }

    /// Invalidates managed requests and refreshes, clears stored credentials and empties the cache.
    ///
    /// Await this call before saving credentials for another user.
    public func endSession() async {
        if let coordinator = pipeline.coordinator { await coordinator.endSession() }
        else { await clearCache() }
    }

    /// Evicts all responses from this client’s HTTP cache.
    public func clearCache() async {
        sessions.clearCache()
    }

    /// Validates and publishes a foreground download at an unused local file URL.
    ///
    /// The destination directory must exist. A file already at the destination is preserved.
    public func download(
        _ endpoint: DownloadEndpoint, to destination: URL, progress: (@Sendable (TransferProgress) -> Void)?
    ) async throws(UlakError) -> URL {
        try await pipeline.download(endpoint, to: destination, progress: progress)
    }

    /// Uploads in the foreground and decodes the final response. Keep source files readable until the call returns.
    public func upload<R>(
        _ endpoint: Endpoint<R>, progress: (@Sendable (TransferProgress) -> Void)?
    ) async throws(UlakError) -> R {
        try await pipeline.send(endpoint, progress: progress)
    }

    /// Executes a typed request using the resolved endpoint, service, and client settings.
    public func send<R>(_ endpoint: Endpoint<R>) async throws(UlakError) -> R {
        try await pipeline.send(endpoint)
    }
}
