import Foundation
import Testing
@testable import Ulak
import UlakCore

@Suite struct AuthenticationTests {
    private let endpoint = Endpoint<Int>.get("orders").auth(.required)

    @Test func sharedRefresh() async throws {
        let storage = Storage()
        let refreshes = Gate(), started = Gate(), release = Gate(), unauthorized = Gate(), replayed = Gate()
        let auth = Authentication(storage: storage, refresh: { tokens in
            #expect(tokens == initial)
            await refreshes.signal()
            await started.signal()
            await release.wait()
            try Task.checkCancellation()
            return renewed
        })
        let stub = StubProtocol.Scenario { request in
            (bearer(request) == "Bearer fresh" ? 200 : 401, Data("7".utf8))
        }
        defer { stub.remove() }
        let client = try Ulak(
            baseURL: stub.baseURL,
            observers: [ClosureObserver { event in
                if event.outcome == .status(401) {
                    // All five old-token requests must be in flight before refresh starts.
                    let index = await unauthorized.signal()
                    await unauthorized.wait(for: 5)
                    // Deliver one old-token 401 only after the new token was used.
                    if index == 5 { await replayed.wait() }
                }
                if event.outcome == .status(200) { await replayed.signal() }
            }],
            authentication: auth, protocolClass: StubProtocol.self
        )

        let first = Task {
            let result = await send(client, endpoint)
            await unauthorized.signal() // Also unblock the test if the first request failed.
            return result
        }
        await unauthorized.wait()
        try #require(stub.requests.map(bearer) == ["Bearer old"])
        let others = (0..<4).map { _ in Task { await send(client, endpoint) } }
        await started.wait()
        #expect(stub.requests.count == 5)
        first.cancel()
        let cancelled = await first.value
        #expect(cancelled.failure?.isCancelled == true)
        await release.signal()
        var successes = 0
        for other in others where try await other.value.get() == 7 { successes += 1 }
        #expect(successes == 4)
        #expect(await refreshes.count == 1)
        #expect(stub.requests.map(bearer) == Array(repeating: "Bearer old", count: 5)
            + Array(repeating: "Bearer fresh", count: 4))
        #expect(await storage.load() == renewed)
    }

    @Test func refreshEndpointBypassesAuthenticationAndMapsResponse() async throws {
        let storage = Storage()
        let stub = StubProtocol.Scenario { request in
            if request.url?.path == "/identity/refresh" {
                return (200, Data(#"{"access":"fresh","refresh":"rotated"}"#.utf8))
            }
            return (bearer(request) == "Bearer fresh" ? 200 : 401, Data("7".utf8))
        }
        defer { stub.remove() }
        let auth = Authentication(storage: storage, refreshEndpoint: { refresh in
            .post("refresh").service(Service(path: "identity")).auth(.required).header("X-Refresh", refresh)
        })
        let client = try Ulak(baseURL: stub.baseURL, defaults: .init(auth: .required),
                              authentication: auth, protocolClass: StubProtocol.self)
        let value = try await client.send(Endpoint<Int>.get("orders"))
        #expect(value == 7)
        #expect(stub.requests.map(bearer) == ["Bearer old", nil, "Bearer fresh"])
        #expect(stub.requests[1].value(forHTTPHeaderField: "X-Refresh") == "original")
        #expect(await storage.load() == renewed)
    }

    @Test func serviceMustOptInAndAdaptedRefreshMustStayInScope() async throws {
        let storage = Storage()
        let stub = StubProtocol.Scenario { _ in (401, Data()) }
        defer { stub.remove() }
        let auth = Authentication(storage: storage, refreshEndpoint: { _ in
            .post("refresh").service(Service(path: "v1"))
        })
        let client = try Ulak(
            baseURL: stub.baseURL, defaults: .init(auth: .required),
            requestInterceptors: [ClosureRequestInterceptor { request in
                var adapted = request
                if request.url?.lastPathComponent == "refresh" {
                    adapted.url = stub.baseURL.appendingPathComponent("v10/refresh")
                }
                return adapted
            }], authentication: auth, protocolClass: StubProtocol.self
        )
        let unauthorized = await send(client, .get("orders").service(Service(path: "other")))
        #expect(unauthorized.failure?.kind == .security)
        #expect(stub.requests.isEmpty)
        let rejected = await send(client, endpoint.service(Service(path: "v1")))
        #expect(rejected.failure?.kind == .security)
        #expect(stub.requests.map(bearer) == ["Bearer old"])
    }

    @Test func logoutDuringRefreshRejectsLateResult() async throws {
        let storage = Storage(), started = Gate(), release = Gate()
        let auth = Authentication(storage: storage, refresh: { _ in
            await started.signal()
            await release.wait() // Deliberately ignore cancellation.
            return renewed
        })
        let script = AttemptScript([.status(401), .status(200)])
        let pipeline = script.pipeline(authentication: auth)
        let coordinator = try #require(pipeline.coordinator)
        let first = Task { try await pipeline.send(endpoint) }
        await started.wait()
        let flight = try #require(await coordinator.refreshTask)
        await coordinator.endSession()
        #expect(await storage.load() == nil)
        await storage.save(accountB)
        await release.signal()
        await flight.value
        let failure = await #expect(throws: UlakError.self) { try await first.value }
        #expect(failure?.isCancelled == true)
        #expect(await storage.load()?.access == "B")
        _ = try await pipeline.send(endpoint)
        #expect(script.requests.map(bearer) == ["Bearer old", "Bearer B"])
    }

    @Test func logoutOrdersClearAfterSuspendedWriteAndCancelsActiveRequests() async throws {
        let started = Gate(), release = Gate(), adapting = Gate(), resume = Gate()
        let storage = Storage { tokens in
            if tokens == renewed {
                await started.signal()
                await release.wait()
            }
        }
        let auth = Authentication(storage: storage, refresh: { _ in renewed })
        let stub = StubProtocol.Scenario { _ in (401, Data()) }
        defer { stub.remove() }
        let client = try Ulak(
            baseURL: stub.baseURL,
            requestInterceptors: [ClosureRequestInterceptor { request in
                if request.url?.lastPathComponent == "pending" {
                    await adapting.signal()
                    await resume.wait()
                }
                return request
            }], authentication: auth, protocolClass: StubProtocol.self
        )
        let pending = Task { await send(client, .get("pending").auth(.required)) }
        await adapting.wait()
        let first = Task {
            let result = await send(client, endpoint)
            await started.signal()
            return result
        }
        await started.wait()
        try #require(stub.requests.map(bearer) == ["Bearer old"])
        let logout = Task { await client.endSession() }
        #expect(await first.value.failure?.isCancelled == true)
        await release.signal()
        await logout.value
        #expect(await storage.load() == nil)
        await storage.save(accountB)
        await resume.signal()
        #expect(await pending.value.failure?.isCancelled == true)
        #expect(stub.requests.count == 1)
        #expect(await storage.load()?.access == "B")
    }

    @Test func cancellationDuringExpiryClear() async throws {
        let clearing = Gate(), release = Gate(), expired = Gate()
        let storage = Storage { tokens in
            if tokens == nil {
                await clearing.signal()
                await release.wait()
            }
        }
        let auth = Authentication(
            storage: storage, authenticator: RejectingAuthenticator(invalid: true),
            isInvalidCredential: { $0 is Rejection },
            onSessionExpired: { await expired.signal() }
        )
        let stub = StubProtocol.Scenario { _ in (401, Data()) }
        defer { stub.remove() }
        let client = try Ulak(baseURL: stub.baseURL, authentication: auth, protocolClass: StubProtocol.self)
        let request = Task { await send(client, endpoint) }
        await clearing.wait()
        request.cancel()
        #expect(await request.value.failure?.isCancelled == true)
        #expect(await expired.count == 0)
        await release.signal()
        await expired.wait()
        #expect(await storage.load() == nil)
    }

    @Test(arguments: [false, true])
    func requestCanFinishWhileExpiryCallbackWaits(cancel: Bool) async throws {
        let notifying = Gate(), release = Gate(), finished = Gate()
        let auth = Authentication(
            storage: Storage(), authenticator: RejectingAuthenticator(invalid: true),
            isInvalidCredential: { $0 is Rejection },
            onSessionExpired: {
                await notifying.signal()
                await release.wait()
                await finished.signal()
            }
        )
        let stub = StubProtocol.Scenario { _ in (401, Data()) }
        defer { stub.remove() }
        let client = try Ulak(baseURL: stub.baseURL, authentication: auth, protocolClass: StubProtocol.self)
        let request = Task { await send(client, endpoint) }
        await notifying.wait()
        if cancel { request.cancel() }
        let error = await request.value.failure
        // The rejection may already have reached the caller before cancellation.
        #expect(error?.kind == .authentication || (cancel && error?.isCancelled == true))
        #expect(await finished.count == 0)
        await release.signal()
        await finished.wait()
    }

    @Test func onlyDefinitiveRejectionExpiresSession() async throws {
        for invalid in [true, false] {
            let storage = Storage(), expired = Gate()
            let auth = Authentication(
                storage: storage, authenticator: RejectingAuthenticator(invalid: invalid),
                isInvalidCredential: { $0 is Rejection },
                onSessionExpired: {
                    #expect(!Task.isCancelled)
                    await expired.signal()
                }
            )
            let stub = StubProtocol.Scenario { _ in (401, Data()) }
            defer { stub.remove() }
            let client = try Ulak(baseURL: stub.baseURL, authentication: auth, protocolClass: StubProtocol.self)
            let result = await send(client, endpoint)
            if invalid {
                #expect(result.failure?.kind == .authentication)
                let next = await send(client, endpoint)
                #expect(next.failure?.kind == .authentication)
                #expect(stub.requests.count == 1)
                #expect(await storage.load() == nil)
                await expired.wait()
                #expect(await expired.count == 1)
            } else {
                #expect(result.failure?.isOffline == true)
                #expect(await storage.load() == initial)
                #expect(await expired.count == 0)
            }
        }
    }
}

private let initial = Tokens(access: "old", refresh: "original", expiresAt: nil)
private let renewed = Tokens(access: "fresh", refresh: "rotated", expiresAt: nil)
private let accountB = Tokens(access: "B", refresh: "B-refresh", expiresAt: nil)
private func bearer(_ request: URLRequest) -> String? { request.value(forHTTPHeaderField: "Authorization") }

private func send(_ client: Ulak, _ call: Endpoint<Int>) async -> Result<Int, UlakError> {
    do { return .success(try await client.send(call)) }
    catch { return .failure(error) }
}

private extension Result where Failure == UlakError {
    var failure: UlakError? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

private struct Rejection: Error {}
private struct RejectingAuthenticator: Authenticator {
    let invalid: Bool

    func refresh(_ tokens: Tokens) async throws -> Tokens {
        if invalid { throw Rejection() }
        throw URLError(.notConnectedToInternet)
    }
}

private actor Storage: TokenStorage {
    private var tokens: Tokens? = initial
    private let beforeWrite: @Sendable (Tokens?) async -> Void
    init(beforeWrite: @escaping @Sendable (Tokens?) async -> Void = { _ in }) {
        self.beforeWrite = beforeWrite
    }
    func load() -> Tokens? { tokens }
    func save(_ value: Tokens?) async {
        await beforeWrite(value)
        tokens = value
    }
}

actor Gate {
    private(set) var count = 0
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    @discardableResult func signal() -> Int {
        count += 1
        for (limit, waiter) in waiters where count >= limit { waiter.resume() }
        waiters.removeAll { $0.0 <= count }
        return count
    }

    func wait(for threshold: Int = 1, sourceLocation: SourceLocation = #_sourceLocation) async {
        guard count < threshold else { return }
        // Cancellation is part of the scenarios. Bound the gate even when its caller is cancelled.
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            guard count < threshold else { return }
            Issue.record("Gate received \(count) of \(threshold) signals", sourceLocation: sourceLocation)
            for (limit, waiter) in waiters where limit == threshold { waiter.resume() }
            waiters.removeAll { $0.0 == threshold }
        }
        await withCheckedContinuation { waiters.append((threshold, $0)) }
        timeout.cancel()
    }
}
