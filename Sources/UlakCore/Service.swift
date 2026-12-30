import Foundation

/// Defaults shared by a client or a service. Endpoint settings take precedence.
public struct RequestOptions: Sendable {
    package private(set) var headers: [String: String] = [:]
    private let privateHeaderNames: Set<String>
    package var auth: AuthMode?
    package var authStrategy: AuthStrategy?
    package var retry: RetryPolicy?
    package var cache: CachePolicy?
    package var connectivity: ConnectivityPolicy?
    package var timeout: TimeInterval?
    package var encoder: (@Sendable () -> JSONEncoder)?
    package var decoder: (@Sendable () -> JSONDecoder)?
    package var responseRules: ResponseRules?

    // Keep an omitted auth setting distinct from an explicit .none at the call site.
    /// Sets an explicit managed authentication mode along with other request defaults.
    ///
    /// Use `privateHeaderNames` on client defaults to remove additional sensitive headers when selecting a service.
    public init(
        headers: [String: String] = [:],
        privateHeaderNames: Set<String> = [],
        timeout: TimeInterval? = nil,
        connectivity: ConnectivityPolicy? = nil,
        cache: CachePolicy? = nil,
        encoder: (@Sendable () -> JSONEncoder)? = nil,
        decoder: (@Sendable () -> JSONDecoder)? = nil,
        responseRules: ResponseRules? = nil,
        retry: RetryPolicy? = nil,
        auth: AuthMode,
        authStrategy: AuthStrategy? = nil
    ) {
        self.init(
            headers: headers, privateHeaderNames: privateHeaderNames,
            timeout: timeout, connectivity: connectivity, cache: cache, encoder: encoder,
            decoder: decoder, responseRules: responseRules, retry: retry, authStrategy: authStrategy
        )
        self.auth = auth
    }

    /// Leaves authentication unspecified so it can inherit a mode from the client.
    ///
    /// A selected service still needs explicit permission on the service or endpoint to use managed credentials.
    public init(
        headers: [String: String] = [:],
        privateHeaderNames: Set<String> = [],
        timeout: TimeInterval? = nil,
        connectivity: ConnectivityPolicy? = nil,
        cache: CachePolicy? = nil,
        encoder: (@Sendable () -> JSONEncoder)? = nil,
        decoder: (@Sendable () -> JSONDecoder)? = nil,
        responseRules: ResponseRules? = nil,
        retry: RetryPolicy? = nil,
        authStrategy: AuthStrategy? = nil
    ) {
        self.privateHeaderNames = Set(privateHeaderNames.map { $0.lowercased() })
        self.authStrategy = authStrategy
        self.retry = retry
        self.connectivity = connectivity
        self.cache = cache
        self.timeout = timeout
        self.encoder = encoder
        self.decoder = decoder
        self.responseRules = responseRules
        addHeaders(headers)
    }

    mutating func addHeaders(_ values: [String: String]) {
        // Within one batch the lexically last spelling wins, independent of dictionary order.
        for (name, value) in values.sorted(by: { $0.key < $1.key }) {
            headers[name.lowercased()] = value
        }
    }

    mutating func removeCredentialHeaders() {
        for name in ["authorization", "proxy-authorization", "cookie", "x-api-key", "x-user"] {
            headers[name] = nil
        }
        for name in privateHeaderNames { headers[name] = nil }
    }

    func overriding(with options: Self) -> Self {
        var result = self
        result.headers.merge(options.headers) { _, new in new }
        result.auth = options.auth ?? auth
        result.authStrategy = options.authStrategy ?? authStrategy
        result.retry = options.retry ?? retry
        result.cache = options.cache ?? cache
        result.connectivity = options.connectivity ?? connectivity
        result.timeout = options.timeout ?? timeout
        result.encoder = options.encoder ?? encoder
        result.decoder = options.decoder ?? decoder
        result.responseRules = options.responseRules ?? responseRules
        return result
    }
}

/// A gateway path prefix with request defaults and its own credential scope.
public struct Service: Sendable {
    package let path: String
    package let defaults: RequestOptions

    /// Creates a service relative to the client’s base URL. The path also limits redirects by whole segments.
    public init(path: String, defaults: RequestOptions = .init()) {
        self.path = path
        self.defaults = defaults
    }
}

/// Groups related endpoint factories under one service.
public protocol EndpointGroup {
    /// The path and defaults shared by the group.
    static var service: Service { get }
}

extension EndpointGroup {
    /// Creates a typed request with this group’s service already selected.
    public static func endpoint<R>(_ method: HTTPMethod, _ path: String) -> Endpoint<R> {
        Endpoint(method, path).service(service)
    }
}
