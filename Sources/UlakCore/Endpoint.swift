import Foundation

/// The HTTP verb used to build a request and determine replay eligibility.
public enum HTTPMethod: String, Sendable {
    /// Retrieves a representation of a resource.
    case get = "GET"
    /// Requests the headers for a resource.
    case head = "HEAD"
    /// Queries the server’s communication options.
    case options = "OPTIONS"
    /// Submits content for processing.
    case post = "POST"
    /// Creates or replaces the target resource.
    case put = "PUT"
    /// Applies a partial change to the target resource.
    case patch = "PATCH"
    /// Requests removal of the target resource.
    case delete = "DELETE"
}

/// A request description whose generic argument is the decoded result.
///
/// Each modifier returns a copy. Endpoint settings override service defaults, which override client defaults.
/// Choose `EmptyResponse` for calls that return no body.
public struct Endpoint<R: Decodable & Sendable>: Sendable {
    package let method: HTTPMethod
    package let path: String
    package private(set) var selectedService: Service?
    package private(set) var requestBody: RequestBody?
    package private(set) var queries: [QuerySource] = []
    package private(set) var usesFullEnvelope = false
    package private(set) var allowsReplay = false
    package private(set) var replayKey: String?
    private var options = RequestOptions()

    /// Creates a request relative to the client’s base URL and any selected service.
    public init(_ method: HTTPMethod, _ path: String) {
        self.method = method
        self.path = path
    }

    /// Builds a GET request for a relative path.
    public static func get(_ path: String) -> Self { Self(.get, path) }
    /// Builds a HEAD request. Use `EmptyResponse` for its bodyless result.
    public static func head(_ path: String) -> Self { Self(.head, path) }
    /// Builds an OPTIONS request to inspect server capabilities.
    public static func options(_ path: String) -> Self { Self(.options, path) }
    /// Builds a POST request. Add the payload with `body(_:)`.
    public static func post(_ path: String) -> Self { Self(.post, path) }
    /// Builds a PUT request to replace a resource.
    public static func put(_ path: String) -> Self { Self(.put, path) }
    /// Builds a PATCH request to update part of a resource.
    public static func patch(_ path: String) -> Self { Self(.patch, path) }
    /// Builds a DELETE request for a relative path.
    public static func delete(_ path: String) -> Self { Self(.delete, path) }

    package func resolvedOptions(defaults: RequestOptions) -> RequestOptions {
        var inherited = defaults
        if let selectedService {
            // Managed token permission never authorizes the client’s raw credential headers.
            inherited.removeCredentialHeaders()
            inherited = inherited.overriding(with: selectedService.defaults)
        }
        return inherited.overriding(with: options)
    }

    private func modified(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }

    /// Selects a path prefix and defaults. Explicitly authorize managed credentials on this service or endpoint.
    public func service(_ service: Service) -> Self {
        modified { $0.selectedService = service }
    }

    /// Sets a header, replacing any value with the same case-insensitive name.
    public func header(_ name: String, _ value: String) -> Self {
        headers([name: value])
    }

    /// Merges headers by case-insensitive name, overriding inherited values.
    public func headers(_ headers: [String: String]) -> Self {
        modified { $0.options.addHeaders(headers) }
    }

    /// Overrides HTTP caching for this request. Only eligible public GETs can use the cache.
    public func cache(_ policy: CachePolicy) -> Self {
        modified { $0.options.cache = policy }
    }

    /// Chooses whether URLSession waits for a connection.
    public func connectivity(_ policy: ConnectivityPolicy) -> Self {
        modified { $0.options.connectivity = policy }
    }

    package var permitsServiceAuthentication: Bool {
        guard let selectedService else { return true }
        let permission = options.auth ?? selectedService.defaults.auth ?? .none
        return permission != .none
    }

    /// Selects managed bearer-token behavior. Explicit `.none` skips token attachment.
    public func auth(_ mode: AuthMode) -> Self {
        modified { $0.options.auth = mode }
    }

    /// Overrides when this request can trigger credential renewal.
    public func authStrategy(_ strategy: AuthStrategy) -> Self {
        modified { $0.options.authStrategy = strategy }
    }

    /// Sets the transient-failure retry policy independently of 401 recovery.
    public func retry(_ policy: RetryPolicy) -> Self {
        modified { $0.options.retry = policy }
    }

    /// Supplies a stable server-recognized key for one logical operation. Use visible ASCII without spaces.
    public func idempotencyKey(_ value: String) -> Self {
        modified {
            $0.replayKey = value
            $0.options.addHeaders(["Idempotency-Key": value])
        }
    }

    /// Permits replay of a write with a matching idempotency key. Transient retries also require an explicit retry policy.
    public func allowReplay(_ enabled: Bool) -> Self {
        modified { $0.allowsReplay = enabled }
    }

    /// Sets the request timeout interval in seconds.
    public func timeout(_ timeout: TimeInterval) -> Self {
        modified { $0.options.timeout = timeout }
    }

    /// Supplies a JSON encoder for model queries and JSON or form bodies.
    public func encoder(_ make: @escaping @Sendable () -> JSONEncoder) -> Self {
        modified { $0.options.encoder = make }
    }

    /// Supplies a JSON decoder for the final result.
    public func decoder(_ make: @escaping @Sendable () -> JSONDecoder) -> Self {
        modified { $0.options.decoder = make }
    }

    /// Appends URL query items in the supplied order, preserving duplicate names.
    public func query(_ items: [URLQueryItem]) -> Self {
        modified { $0.queries.append(.items(items)) }
    }

    /// Appends one field. Arrays repeat the name and null values are omitted.
    public func query(_ name: String, _ value: QueryValue) -> Self {
        query([name: value])
    }

    /// Appends heterogeneous fields in key order.
    public func query(_ values: [String: QueryValue]) -> Self {
        modified { $0.queries.append(.model(values)) }
    }

    /// Appends integer fields such as a page number and page size.
    public func query(_ values: [String: Int]) -> Self {
        query(values.mapValues(QueryValue.int))
    }

    /// Appends fields from a flat model. Use a custom encoder for nested values.
    public func query<B: Encodable & Sendable>(_ model: B) -> Self {
        modified { $0.queries.append(.model(model)) }
    }

    /// Uses a custom mapping from a model to ordered query items.
    public func query<B: Encodable & Sendable>(
        _ model: B, encoder: @escaping @Sendable (B) throws -> [URLQueryItem]
    ) -> Self {
        modified { $0.queries.append(.custom { try encoder(model) }) }
    }

    /// Replaces the inherited validation, payload extraction, and error mapping rules.
    public func responseRules(_ rules: ResponseRules) -> Self {
        modified { $0.options.responseRules = rules }
    }

    /// Skips payload extraction while keeping validation. Set the result type to the entire response envelope.
    public func fullEnvelope() -> Self {
        modified { $0.usesFullEnvelope = true }
    }

    /// Sets the request payload and replaces any previously supplied body.
    public func body(_ body: RequestBody) -> Self {
        modified { $0.requestBody = body }
    }
}
