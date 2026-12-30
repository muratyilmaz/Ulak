import Foundation
import Testing
@testable import Ulak
import UlakCore

@Suite struct ReplayTests {
    private let get = Endpoint<Int>.get("orders")
    private let hybrid = AuthStrategy.hybrid(threshold: .seconds(60))
    private let proactive = AuthStrategy.proactive(threshold: .seconds(60))

    @Test func privateClientHeadersStayAtTheBaseService() throws {
        let fields = ["x-API-key": "client-key", "X-USER": "user", "Accept": "text/plain", "X-Account": "client"]
        let builder = RequestBuilder(
            baseURL: URL(string: "https://example.test")!,
            defaults: .init(headers: fields, privateHeaderNames: ["x-ACCOUNT"], auth: .none)
        )
        let base = try builder.build(get)
        for (name, value) in fields { #expect(base.value(forHTTPHeaderField: name) == value) }

        let remote = try builder.build(get.service(Service(path: "other")).auth(.required))
        #expect(remote.value(forHTTPHeaderField: "X-API-Key") == nil)
        #expect(remote.value(forHTTPHeaderField: "X-User") == nil)
        #expect(remote.value(forHTTPHeaderField: "X-Account") == nil)
        #expect(remote.value(forHTTPHeaderField: "Accept") == "text/plain")

        let service = Service(path: "other", defaults: .init(headers: ["X-API-Key": "service-key", "X-Account": "local"]))
        let explicit = try builder.build(get.service(service).header("X-User", "endpoint-user"))
        #expect(explicit.value(forHTTPHeaderField: "X-API-Key") == "service-key")
        #expect(explicit.value(forHTTPHeaderField: "X-Account") == "local")
        #expect(explicit.value(forHTTPHeaderField: "X-User") == "endpoint-user")
    }

    @Test func authReplayMatrix() async throws {
        let user = Account(old)
        let script = AttemptScript([.status(503), .status(401), .status(503), .status(503), .status(200)])
        let failure = await #expect(throws: UlakError.self) {
            try await script.pipeline(authentication: user.auth).send(get.auth(.optional).authStrategy(hybrid))
        }
        #expect(failure?.statusCode == 503)
        #expect(script.events.map(\.outcome) == [.status(503), .status(401), .status(503), .status(503)])
        #expect(script.events.map(\.attempt) == [1, 2, 3, 4])
        #expect(Set(script.events.map(\.requestID)).count == 1)
        #expect(script.requests.map(bearer) == ["Bearer old", "Bearer old", "Bearer new", "Bearer new"])
        #expect(await user.refreshes == 1)
        #expect(script.delays == [.seconds(1), .seconds(2)])
        #expect(script.transforms == 1)

        let second = AttemptScript([.status(401), .status(503), .status(401), .status(200)])
        let other = Account(old)
        let second401 = await #expect(throws: UlakError.self) {
            try await second.pipeline(authentication: other.auth).send(get.auth(.required))
        }
        #expect(second401?.statusCode == 401)
        #expect(second.requests.map(bearer) == ["Bearer old", "Bearer new", "Bearer new"])
        #expect(await other.refreshes == 1)
    }

    @Test func missingAndMalformedTokens() async throws {
        for tokens in [nil, Tokens(access: "", refresh: "r"), Tokens(access: "a\nb", refresh: "r")] {
            let user = Account(tokens)
            let script = AttemptScript([.status(401), .status(200)])
            let pipeline = script.pipeline(authentication: user.auth)
            let required = await #expect(throws: UlakError.self) { try await pipeline.send(get.auth(.required)) }
            #expect(required?.kind == .authentication)
            #expect(script.requests.isEmpty)
            let optional = await #expect(throws: UlakError.self) { try await pipeline.send(get.auth(.optional)) }
            #expect(optional?.statusCode == 401)
            #expect(script.requests.map(bearer) == [nil])
            #expect(await user.refreshes == 0)
        }
        let script = AttemptScript([.status(200)])
        let pipeline = script.pipeline()
        let required = await #expect(throws: UlakError.self) { try await pipeline.send(get.auth(.required)) }
        #expect(required?.kind == .authentication)
        #expect(try await pipeline.send(get.auth(.optional)) == 7)
        #expect(script.requests.map(bearer) == [nil])
    }

    @Test func serviceAndEndpointPermissions() async throws {
        let user = Account(old)
        let script = AttemptScript([.status(401), .status(200), .status(200), .status(200)])
        let pipeline = script.pipeline(defaults: .init(auth: .optional), authentication: user.auth)
        let other = get.service(Service(path: "other"))
        let forbidden = await #expect(throws: UlakError.self) { try await pipeline.send(other) }
        #expect(forbidden?.kind == .security)
        #expect(script.requests.isEmpty)
        let anonymous = get.service(Service(path: "public", defaults: .init(auth: .none)))
        let rejected = await #expect(throws: UlakError.self) { try await pipeline.send(anonymous) }
        #expect(rejected?.statusCode == 401)
        #expect(try await pipeline.send(anonymous.auth(.required)) == 7)
        let permitted = get.service(Service(path: "private", defaults: .init(auth: .optional)))
        #expect(try await pipeline.send(permitted.auth(.none)) == 7)
        #expect(try await pipeline.send(permitted) == 7)
        #expect(script.requests.map(bearer) == [nil, "Bearer old", nil, "Bearer old"])
        #expect(await user.refreshes == 0)
    }

    @Test func newServicesCannotInheritClientCredentialHeaders() async throws {
        let builder = RequestBuilder(baseURL: URL(string: "https://example.test")!, defaults: .init(headers: [
            "AUTHORIZATION": "Bearer private", "Cookie": "id=private", "Proxy-Authorization": "private",
            "Accept": "application/json"
        ]))
        let other = get.service(Service(path: "other"))
        for endpoint in [
            other, other.auth(.none), other.auth(.optional), other.auth(.required),
            get.service(Service(path: "v1", defaults: .init(auth: .optional))),
            get.service(Service(path: "v1", defaults: .init(auth: .required)))
        ] {
            let request = try builder.build(endpoint)
            #expect(bearer(request) == nil)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.value(forHTTPHeaderField: "Proxy-Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        }
        let service = Service(path: "v1", defaults: .init(headers: [
            "Authorization": "Basic service", "Cookie": "id=service"
        ], auth: .optional))
        #expect(try bearer(builder.build(get.service(service))) == "Basic service")
        let explicit = try builder.build(get.service(service).header("Proxy-Authorization", "Basic endpoint"))
        #expect(explicit.value(forHTTPHeaderField: "Cookie") == "id=service")
        #expect(explicit.value(forHTTPHeaderField: "Proxy-Authorization") == "Basic endpoint")
        #expect(try bearer(builder.build(get.service(service).header("Authorization", "Basic endpoint"))) == "Basic endpoint")
        #expect(try bearer(builder.build(get)) == "Bearer private")

        for mode in [AuthMode.optional, .required] {
            let user = Account(mode == .optional ? nil : old)
            let script = AttemptScript([.status(200)])
            let pipeline = script.pipeline(defaults: builder.defaults, authentication: user.auth)
            #expect(try await pipeline.send(other.auth(mode)) == 7)
            let request = try #require(script.requests.first)
            #expect(bearer(request) == (mode == .optional ? nil : "Bearer old"))
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.value(forHTTPHeaderField: "Proxy-Authorization") == nil)
        }
    }

    @Test func thresholdAndUnauthorizedStrategies() async throws {
        for strategy in [proactive, hybrid] {
            let user = Account(Tokens(access: "old", refresh: "r", expiresAt: Date().addingTimeInterval(30)))
            let script = AttemptScript([.status(200)])
            let pipeline = script.pipeline(defaults: .init(auth: .required, authStrategy: strategy), authentication: user.auth)
            #expect(try await pipeline.send(get) == 7)
            #expect(script.requests.map(bearer) == ["Bearer new"])
            #expect(await user.refreshes == 1)
        }

        let service = Service(path: "v1", defaults: .init(auth: .optional, authStrategy: proactive))
        let user = Account(Tokens(access: "old", refresh: "r", expiresAt: .distantFuture))
        let script = AttemptScript([.status(401), .status(401), .status(200)])
        let pipeline = script.pipeline(defaults: .init(authStrategy: hybrid), authentication: user.auth)
        let failure = await #expect(throws: UlakError.self) { try await pipeline.send(get.service(service)) }
        #expect(failure?.statusCode == 401)
        #expect(await user.refreshes == 0)
        #expect(try await pipeline.send(get.service(service).authStrategy(.reactive)) == 7)
        #expect(script.requests.map(bearer) == ["Bearer old", "Bearer old", "Bearer new"])

        let expired = Account(Tokens(access: "old", refresh: "r", expiresAt: .distantPast))
        let reactive = AttemptScript([.status(200)])
        #expect(try await reactive.pipeline(authentication: expired.auth).send(get.auth(.required)) == 7)
        #expect(reactive.requests.map(bearer) == ["Bearer old"])
        #expect(await expired.refreshes == 0)
    }

    @Test func hybridReplaysWithTheFreshShortLivedToken() async throws {
        let user = Account(old)
        let auth = Authentication(storage: user, refresh: { _ in
            let fresh = await user.rotate()
            return Tokens(access: fresh.access, refresh: fresh.refresh, expiresAt: Date().addingTimeInterval(30))
        })
        let script = AttemptScript([.status(401), .status(200)])
        let pipeline = script.pipeline(authentication: auth)
        #expect(try await pipeline.send(get.auth(.required).authStrategy(hybrid)) == 7)
        #expect(script.requests.map(bearer) == ["Bearer old", "Bearer new"])
        #expect(await user.refreshes == 1)
    }

    @Test func expiredProactiveRenewalCannotAuthorizeASend() async throws {
        let expired = Tokens(access: "expired", refresh: "r", expiresAt: .distantPast)
        let auth = Authentication(storage: Account(expired), refresh: { _ in expired })
        let script = AttemptScript([.status(200)])
        let failure = await #expect(throws: UlakError.self) {
            try await script.pipeline(authentication: auth).send(get.auth(.required).authStrategy(proactive))
        }
        #expect(failure?.kind == .authentication)
        #expect(script.requests.isEmpty)
    }

    @Test func unauthorizedReplayRequiresSafeBodyAndOperation() async throws {
        let post = Endpoint<Int>.post("orders").auth(.required).body(.data(Data([1])))
        let user = Account(old)
        for operation in [post, post.allowReplay(true), post.idempotencyKey("key")] {
            let script = AttemptScript([.status(401), .status(200)])
            let error = await #expect(throws: UlakError.self) {
                try await script.pipeline(authentication: user.auth).send(operation)
            }
            #expect(error?.statusCode == 401)
            #expect(script.requests.count == 1)
        }
        let allowed = post.allowReplay(true).idempotencyKey("key")
        let stream = ClosureRequestInterceptor { request in
            var request = request
            request.httpBodyStream = InputStream(data: Data([1]))
            return request
        }
        let streamed = AttemptScript([.status(401), .status(200)])
        let error = await #expect(throws: UlakError.self) {
            try await streamed.pipeline(interceptors: [stream], authentication: user.auth).send(allowed)
        }
        #expect(error?.statusCode == 401)
        #expect(streamed.requests.count == 1)
        #expect(await user.refreshes == 0)

        let replay = AttemptScript([.status(401), .status(200)])
        #expect(try await replay.pipeline(authentication: user.auth).send(allowed) == 7)
        #expect(replay.requests.map { $0.value(forHTTPHeaderField: "Idempotency-Key") } == ["key", "key"])
        #expect(await user.refreshes == 1)
    }

    @Test func adaptedRequestMustStillCarryRequiredCredentials() async throws {
        for value in [nil, "", " "] {
            let user = Account(old)
            let script = AttemptScript([.status(401)])
            let remove = ClosureRequestInterceptor { original in
                var request = original
                request.setValue(value, forHTTPHeaderField: "Authorization")
                return request
            }
            let pipeline = script.pipeline(interceptors: [remove], authentication: user.auth)
            let failure = await #expect(throws: UlakError.self) { try await pipeline.send(get.auth(.required)) }
            #expect(failure?.kind == .authentication)
            #expect(script.requests.isEmpty)
            #expect(await user.refreshes == 0)
        }
    }

    @Test func refreshEndpointCannotRefreshItself() async throws {
        let user = Account(old)
        let script = AttemptScript([.status(401), .status(401), .status(200)])
        let auth = Authentication(storage: user, refreshEndpoint: { _ in .get("refresh").auth(.required) })
        let error = await #expect(throws: UlakError.self) {
            try await script.pipeline(authentication: auth).send(get.auth(.required))
        }
        #expect(error?.statusCode == 401)
        #expect(script.requests.map(bearer) == ["Bearer old", nil])
    }

    @Test func activeRenewalHoldsFreshCallers() async throws {
        let user = Account(old)
        let (hold, resume) = AsyncStream.makeStream(of: Void.self)
        defer { resume.finish() }
        let auth = Authentication(storage: user, refresh: { _ in
            for await _ in hold { break }
            return await user.rotate()
        })
        let script = AttemptScript([.status(401), .status(200), .status(200)])
        let pipeline = script.pipeline(authentication: auth)
        let coordinator = try #require(pipeline.coordinator)
        let first = Task { try await pipeline.send(get.auth(.required)) }
        try await waitForWaiters(1, coordinator)
        let second = Task { try await pipeline.send(get.auth(.optional)) }
        let cancelled = Task { try await coordinator.token(for: .required, strategy: .reactive) }
        try await waitForWaiters(3, coordinator)
        #expect(script.requests.map(bearer) == ["Bearer old"])
        cancelled.cancel()
        let error = await #expect(throws: UlakError.self) { try await cancelled.value }
        #expect(error?.isCancelled == true)
        resume.finish()
        #expect(try await first.value == 7)
        #expect(try await second.value == 7)
        #expect(script.requests.map(bearer) == ["Bearer old", "Bearer new", "Bearer new"])
        #expect(await user.refreshes == 1)
    }

    private func waitForWaiters(_ count: Int, _ coordinator: RefreshCoordinator) async throws {
        let limit = ContinuousClock.now + .seconds(3)
        while await coordinator.waiterCount < count, ContinuousClock.now < limit { await Task.yield() }
        try #require(await coordinator.waiterCount == count)
    }
}

private let old = Tokens(access: "old", refresh: "r")
private func bearer(_ request: URLRequest) -> String? { request.value(forHTTPHeaderField: "Authorization") }

private actor Account: TokenStorage {
    private var stored: Tokens?
    private(set) var refreshes = 0

    init(_ tokens: Tokens?) { stored = tokens }
    func load() -> Tokens? { stored }
    func save(_ value: Tokens?) { stored = value }
    func rotate() -> Tokens {
        refreshes += 1
        return Tokens(access: "new", refresh: "rotated")
    }
    nonisolated var auth: Authentication { Authentication(storage: self, refresh: { _ in await self.rotate() }) }
}
