import Foundation
import UlakCore

actor RefreshCoordinator {
    struct Credential: Sendable {
        let tokens: Tokens
        let version: UInt64
    }

    // Link the active request to its refresh continuation across pipeline suspensions.
    @TaskLocal private static var requestID: UUID?

    private typealias Waiter = CheckedContinuation<Result<Tokens, UlakError>, Never>
    private let authentication: Authentication
    private let clearCache: @Sendable () -> Void
    private let send: @Sendable (Endpoint<Tokens>) async throws -> Tokens
    private var generation: UInt64 = 0
    private var version: UInt64 = 0
    private var current: Tokens?
    private var active: [UUID: @Sendable () -> Void] = [:]
    private var waiters: [UUID: Waiter] = [:]
    private(set) var refreshTask: Task<Void, Never>?
    private var writing: Task<Void, Never>?
    private var clearing: Task<Void, Never>?

    init(
        _ authentication: Authentication, clearCache: @escaping @Sendable () -> Void,
        send: @escaping @Sendable (Endpoint<Tokens>) async throws -> Tokens
    ) {
        self.authentication = authentication
        self.clearCache = clearCache
        self.send = send
    }

    // Own the whole logical request so logout also reaches adaptation, retries and URLSession.
    func run<R: Sendable>(
        _ operation: @escaping @Sendable () async throws(UlakError) -> R
    ) async throws(UlakError) -> R {
        guard clearing == nil, !Task.isCancelled else { throw UlakError(.cancelled) }
        let id = UUID()
        let session = generation
        let task = Task<Result<R, UlakError>, Never> {
            await Self.$requestID.withValue(id) {
                do throws(UlakError) { return .success(try await operation()) }
                catch { return .failure(error) }
            }
        }
        active[id] = { task.cancel() }
        defer { active[id] = nil }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled else { throw UlakError(.cancelled) }
        if session != generation {
            if case .failure(let error) = result, error.kind == .authentication { throw error }
            throw UlakError(.cancelled)
        }
        return try result.get()
    }

    var waiterCount: Int { waiters.count }

    func token(for mode: AuthMode, strategy: AuthStrategy) async throws(UlakError) -> Tokens? {
        try await credential(for: mode, strategy: strategy)?.tokens
    }

    func credential(
        for mode: AuthMode, strategy: AuthStrategy, afterRefresh: Bool = false
    ) async throws(UlakError) -> Credential? {
        guard !Task.isCancelled, clearing == nil else { throw UlakError(.cancelled) }
        guard mode != .none else { return nil }
        let session = generation
        let initialVersion = version
        if current == nil {
            let loaded = await authentication.storage.load()
            guard session == generation, !Task.isCancelled else { throw UlakError(.cancelled) }
            // Another initial load or even a rotation may have completed during suspension.
            if current == nil, let loaded, Self.usable(loaded) { current = loaded }
        }
        guard let tokens = current else {
            if mode == .optional { return nil }
            throw UlakError(.authentication)
        }
        // Always join an active renewal. A newly issued token may itself be short-lived.
        let threshold = strategy.refreshThreshold
        if refreshTask != nil {
            _ = try await refresh(after: version)
        } else if !afterRefresh, initialVersion == version, let threshold,
                  let expiry = tokens.expiresAt, expiry.timeIntervalSinceNow <= threshold {
            _ = try await refresh(after: version)
        }
        guard session == generation, !Task.isCancelled, let current else { throw UlakError(.cancelled) }
        if threshold != nil, let expiry = current.expiresAt, expiry <= Date() {
            throw UlakError(.authentication)
        }
        return Credential(tokens: current, version: version)
    }

    private static func usable(_ tokens: Tokens) -> Bool {
        !tokens.access.isEmpty && tokens.access.utf8.allSatisfy { (33...126).contains($0) }
    }

    func refresh(after version: UInt64) async throws(UlakError) -> Tokens {
        guard !Task.isCancelled, clearing == nil else { throw UlakError(.cancelled) }
        guard let current else { throw UlakError(.authentication) }
        guard version == self.version else { return current }
        let id = Self.requestID ?? UUID()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (waiter: Waiter) in
                waiters[id] = waiter
                if refreshTask == nil {
                    let session = generation
                    refreshTask = Task { await renew(current, session: session) }
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
        guard !Task.isCancelled else { throw UlakError(.cancelled) }
        return try result.get()
    }

    private func cancelWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(returning: .failure(UlakError(.cancelled)))
    }

    private func renew(_ tokens: Tokens, session: UInt64) async {
        guard generation == session else { return }
        do {
            let updated: Tokens
            switch authentication.refresh {
            case .custom(let refresh): updated = try await refresh(tokens)
            case .endpoint(let endpoint): updated = try await send(endpoint(tokens.refresh))
            }
            guard generation == session else { return }
            guard Self.usable(updated) else {
                finish(.failure(UlakError(.authentication)))
                return
            }
            let write = Task { await authentication.storage.save(updated) }
            writing = write
            await write.value
            guard generation == session else { return }
            writing = nil
            current = updated
            version &+= 1
            finish(.success(updated))
        } catch {
            guard generation == session else { return }
            let failure = Self.failure(error)
            switch failure.kind {
            case .connectivity, .cancelled, .security:
                finish(.failure(failure))
            default:
                if authentication.isInvalidCredential(error) {
                    await invalidate(expired: true)
                } else {
                    finish(.failure(failure))
                }
            }
        }
    }

    private static func failure(_ error: any Error) -> UlakError {
        if let failure = error as? UlakError { return failure }
        let kind: UlakError.Kind = switch (error as? URLError)?.code {
        case .notConnectedToInternet: .connectivity(.noInternet)
        case .timedOut: .connectivity(.timeout)
        case .networkConnectionLost: .connectivity(.connectionLost)
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: .connectivity(.hostUnreachable)
        case .cancelled: .cancelled
        default: error is CancellationError ? .cancelled : .authentication
        }
        return UlakError(kind, underlyingError: error)
    }

    private func finish(_ result: Result<Tokens, UlakError>) {
        refreshTask = nil
        let pending = waiters
        waiters.removeAll()
        for waiter in pending.values { waiter.resume(returning: result) }
    }

    func endSession() async {
        if let clearing { await clearing.value }
        else { await invalidate(expired: false) }
    }

    private func invalidate(expired: Bool) async {
        // Expiring waiters must still react to cancellation while storage is clearing.
        // Other active requests stop immediately, including those adapting or retrying.
        if !expired { refreshTask?.cancel() }
        refreshTask = nil
        for (id, cancel) in active where !expired || waiters[id] == nil { cancel() }
        active.removeAll()
        generation &+= 1
        version &+= 1
        current = nil
        if !expired { finish(.failure(UlakError(.cancelled))) }

        // Storage may be a reentrant actor. A save already in progress must precede the clear.
        let write = writing
        writing = nil
        let clear = Task {
            await write?.value
            await authentication.storage.save(nil)
            clearCache()
            if expired { finish(.failure(UlakError(.authentication))) }
            clearing = nil
        }
        clearing = clear
        await clear.value
        // The callback can await the original request without creating a cycle.
        if expired { await authentication.onSessionExpired() }
    }
}
