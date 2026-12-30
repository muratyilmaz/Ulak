import Foundation

/// The access and refresh credentials for one user session.
public struct Tokens: Decodable, Equatable, Sendable {
    /// The bearer token. Use a nonempty string of visible ASCII characters.
    public let access: String
    /// The credential passed to the refresh endpoint when renewal is needed.
    public let refresh: String
    /// The access token’s expiration time, or `nil` when the server omits it.
    public let expiresAt: Date?

    /// Creates credentials from a sign-in or renewal response.
    public init(access: String, refresh: String, expiresAt: Date? = nil) {
        self.access = access
        self.refresh = refresh
        self.expiresAt = expiresAt
    }
}

/// App-owned storage for the active account’s credentials.
///
/// Make writes complete before returning so session changes can safely wait for them.
public protocol TokenStorage: Sendable {
    /// Reads saved credentials, returning `nil` for a signed-out user.
    func load() async -> Tokens?
    /// Replaces the credentials, or removes them when passed `nil`.
    func save(_ tokens: Tokens?) async
}

/// An app-defined way to renew credentials outside Ulak’s refresh endpoint.
public protocol Authenticator: Sendable {
    /// Returns the replacement pair without updating storage directly.
    func refresh(_ tokens: Tokens) async throws -> Tokens
}

/// Controls managed bearer tokens. Use `none` to skip attachment, `optional` to use available credentials, or `required` to fail when they are missing.
public enum AuthMode: Sendable { case none, optional, required }
/// Determines when a request can start a shared token renewal.
public enum AuthStrategy: Sendable {
    /// Refreshes after an eligible 401. This is the default.
    case reactive
    /// Refreshes before sending if a known expiration is within the threshold.
    case proactive(threshold: Duration)
    /// Combines proactive renewal with recovery from an eligible 401.
    case hybrid(threshold: Duration)

    package var reactsToUnauthorized: Bool {
        switch self {
        case .reactive, .hybrid: true
        case .proactive: false
        }
    }

    package var refreshThreshold: TimeInterval? {
        switch self {
        case .reactive: nil
        case .proactive(let threshold), .hybrid(let threshold): max(.zero, threshold) / .seconds(1)
        }
    }
}

/// Connects a single user’s token store to the client’s shared renewal process.
///
/// Return `true` from `isInvalidCredential` only for a definitive rejection of the refresh credential.
/// Ulak clears the session before invoking `onSessionExpired`.
public struct Authentication: Sendable {
    package enum Refresh: Sendable {
        case custom(@Sendable (Tokens) async throws -> Tokens)
        case endpoint(@Sendable (String) -> Endpoint<Tokens>)
    }

    package let storage: any TokenStorage
    package let refresh: Refresh
    package let isInvalidCredential: @Sendable (any Error) -> Bool
    package let onSessionExpired: @Sendable () async -> Void

    /// Uses a closure that returns replacement tokens. Ulak owns the write to storage.
    public init(
        storage: any TokenStorage,
        refresh: @escaping @Sendable (Tokens) async throws -> Tokens,
        isInvalidCredential: @escaping @Sendable (any Error) -> Bool = { _ in false },
        onSessionExpired: @escaping @Sendable () async -> Void = {}
    ) {
        self.storage = storage
        self.refresh = .custom(refresh)
        self.isInvalidCredential = isInvalidCredential
        self.onSessionExpired = onSessionExpired
    }

    /// Delegates renewal to an authenticator shared by the app.
    public init(
        storage: any TokenStorage,
        authenticator: any Authenticator,
        isInvalidCredential: @escaping @Sendable (any Error) -> Bool = { _ in false },
        onSessionExpired: @escaping @Sendable () async -> Void = {}
    ) {
        self.init(
            storage: storage, refresh: authenticator.refresh,
            isInvalidCredential: isInvalidCredential, onSessionExpired: onSessionExpired
        )
    }

    /// Builds a refresh request from the stored refresh string.
    ///
    /// The request must decode as `Tokens`. Ulak skips managed authorization and caching for this request.
    public init(
        storage: any TokenStorage,
        refreshEndpoint: @escaping @Sendable (String) -> Endpoint<Tokens>,
        isInvalidCredential: @escaping @Sendable (any Error) -> Bool = { _ in false },
        onSessionExpired: @escaping @Sendable () async -> Void = {}
    ) {
        self.storage = storage
        self.refresh = .endpoint(refreshEndpoint)
        self.isInvalidCredential = isInvalidCredential
        self.onSessionExpired = onSessionExpired
    }
}
