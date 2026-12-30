import Foundation
import Testing
@testable import Ulak
import UlakCore

@Suite(.timeLimit(.minutes(1))) struct CacheTests {
    @Test func definitiveExpiryClearsCacheBeforeNotification() async throws {
        let script = AttemptScript([.status(401)])
        let pipeline = script.pipeline()
        let session = pipeline.sessions.session(for: .failFast, cache: .useProtocolCachePolicy)
        let cache = try #require(session.configuration.urlCache)
        let request = URLRequest(url: script.baseURL.appendingPathComponent("public"))
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        cache.storeCachedResponse(CachedURLResponse(response: response, data: Data([1])), for: request)
        try #require(cache.cachedResponse(for: request) != nil)
        let notified = Gate()
        let auth = Authentication(
            storage: CacheTokens(), refresh: { _ in throw UlakError(.authentication) },
            isInvalidCredential: { _ in true },
            onSessionExpired: {
                #expect(cache.cachedResponse(for: request) == nil)
                await notified.signal()
            }
        )
        let call = Endpoint<Int>.get("private").auth(.required)
        let failure = await #expect(throws: UlakError.self) { try await pipeline.authenticating(auth).send(call) }
        #expect(failure?.kind == .authentication)
        await notified.wait()
    }

    @Test func anonymousCacheOnly() async throws {
        let stub = StubProtocol.Scenario { _ in (204, Data()) }
        defer { stub.remove() }
        let lateHeader = ClosureRequestInterceptor { original in
            var request = original
            request.cachePolicy = .returnCacheDataElseLoad
            if request.url?.lastPathComponent == "adapted" {
                request.setValue("42", forHTTPHeaderField: "X-User")
            }
            if request.url?.lastPathComponent == "changed" { request.httpMethod = "POST" }
            return request
        }
        let client = try Ulak(
            baseURL: stub.baseURL, requestInterceptors: [lateHeader],
            authentication: Authentication(storage: CacheTokens(), refresh: { $0 }),
            protocolClass: StubProtocol.self
        )
        let endpoint = Endpoint<EmptyResponse>.get("same").auth(.none).cache(.useProtocolCachePolicy)
        _ = try await client.send(endpoint)
        for call in [
            endpoint.auth(.required), endpoint.auth(.optional),
            endpoint.header("aUtHoRiZaTiOn", "Basic private"),
            endpoint.header("Cookie", "id=private"), endpoint.header("Proxy-Authorization", "secret"),
            endpoint.header("X-API-Key", "user"), endpoint.cache(.disabled),
            .get("same").auth(.none), .get("same").cache(.useProtocolCachePolicy),
            .get("adapted").auth(.none).cache(.useProtocolCachePolicy),
            .get("changed").auth(.none).cache(.useProtocolCachePolicy),
            .post("same").auth(.none).cache(.useProtocolCachePolicy)
        ] {
            _ = try await client.send(call)
        }
        let requests = stub.requests
        try #require(requests.count == 13)
        #expect(requests.first?.cachePolicy == .useProtocolCachePolicy)
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer token")
        #expect(requests.dropFirst().allSatisfy { $0.cachePolicy == .reloadIgnoringLocalCacheData })
    }

    @Test(.disabled(if: try CacheFixture.loopbackRestricted(), "Sandbox denies loopback bind"))
    func protocolCaching() async throws {
        let origin = try CacheFixture()
        let client = try Ulak(baseURL: URL(string: "https://example.test")!)
        let sessions = client.sessions
        let enabled = sessions.session(for: .failFast, cache: .useProtocolCachePolicy)
        let disabled = sessions.session(for: .failFast)
        func fetch(_ path: String, using session: URLSession, token: Bool = false) async throws -> Data {
            var request = URLRequest(url: origin.baseURL.appendingPathComponent(path), timeoutInterval: 5)
            if token { request.setValue("Bearer token", forHTTPHeaderField: "Authorization") }
            let scope = try TargetScope(baseURL: URL(string: "https://127.0.0.1")!, service: nil)
            let policy: CachePolicy = session === disabled ? .disabled : .useProtocolCachePolicy
            let delegate = SessionDelegate(scope: scope, pins: [], cache: policy)
            return try await session.data(for: request, delegate: delegate).0
        }

        let first = try await fetch("fresh", using: enabled)
        #expect(try await fetch("fresh", using: enabled) == first)
        #expect(origin.hits("fresh") == 1)
        #expect(try await fetch("fresh", using: disabled, token: true) != first)
        #expect(try await fetch("fresh", using: enabled) == first)
        #expect(origin.hits("fresh") == 2)

        let other = Sessions(protocolClass: nil)
        let separate = other.session(for: .failFast, cache: .useProtocolCachePolicy)
        #expect(try await fetch("fresh", using: separate) != first)
        #expect(origin.hits("fresh") == 3)

        let body = try await fetch("revalidate", using: enabled)
        #expect(try await fetch("revalidate", using: enabled) == body)
        #expect(origin.validator == "\"v1\"")
        #expect(origin.hits("revalidate") == 2)

        for path in ["no-store", "private", "cookie"] {
            _ = try await fetch(path, using: enabled)
            _ = try await fetch(path, using: enabled)
            #expect(origin.hits(path) == 2, "Unexpected hit count for \(path)")
        }
        _ = try await fetch("disabled", using: disabled)
        _ = try await fetch("disabled", using: enabled)
        #expect(origin.hits("disabled") == 2)

        _ = try await fetch("clear", using: enabled)
        await client.clearCache()
        _ = try await fetch("clear", using: enabled)
        #expect(origin.hits("clear") == 2)
        await client.endSession()
        _ = try await fetch("clear", using: enabled)
        #expect(origin.hits("clear") == 3)
    }

    @Test func rejectsCredentialsOnCachedRedirects() async throws {
        let url = URL(string: "https://redirect.test/path")!
        let scope = try TargetScope(baseURL: url, service: nil)
        let sessions = Sessions(protocolClass: nil)
        let session = sessions.session(for: .failFast, cache: .useProtocolCachePolicy)
        let task = session.dataTask(with: url)
        let response = HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil)!
        for field in ["Authorization", "Cookie", "Proxy-Authorization"] {
            let delegate = SessionDelegate(scope: scope, pins: [], cache: .useProtocolCachePolicy)
            var redirected = URLRequest(url: url)
            redirected.setValue("secret", forHTTPHeaderField: field)
            let decision = await delegate.urlSession(
                session, task: task, willPerformHTTPRedirection: response, newRequest: redirected
            )
            #expect(decision == nil)
            #expect(delegate.securityFailure?.kind == .security)
        }
    }

    @Test func optionPrecedence() {
        let defaults = RequestOptions(cache: .useProtocolCachePolicy, auth: .none)
        let service = Service(path: "v1", defaults: .init(cache: .disabled))
        let endpoint = Endpoint<EmptyResponse>.get("public")
        #expect(endpoint.resolvedOptions(defaults: defaults).cache == .useProtocolCachePolicy)
        #expect(endpoint.service(service).resolvedOptions(defaults: defaults).cache == .disabled)
        let override = endpoint.service(service).cache(.useProtocolCachePolicy)
        #expect(override.resolvedOptions(defaults: defaults).cache == .useProtocolCachePolicy)
    }

    @Test func sessionIsolation() throws {
        let sessions = Sessions(protocolClass: nil, cacheCapacity: .init(memory: 123456, disk: 234567))
        for policy: ConnectivityPolicy in [.failFast, .waitForConnection] {
            let disabled = sessions.session(for: policy)
            let enabled = sessions.session(for: policy, cache: .useProtocolCachePolicy)
            #expect(enabled !== disabled)
            #expect(enabled === sessions.session(for: policy, cache: .useProtocolCachePolicy))
            #expect(enabled.configuration.waitsForConnectivity == (policy == .waitForConnection))
            #expect(disabled.configuration.urlCache == nil)
            let cache = try #require(enabled.configuration.urlCache)
            #expect(cache.memoryCapacity == 123456)
            #expect(cache.diskCapacity == 234567)
            for session in [disabled, enabled] {
                #expect(session.configuration.urlCredentialStorage == nil)
                #expect(session.configuration.httpCookieStorage == nil)
                #expect(!session.configuration.httpShouldSetCookies)
            }
        }
    }
}

private actor CacheTokens: TokenStorage {
    func load() -> Tokens? { Tokens(access: "token", refresh: "refresh") }
    func save(_ tokens: Tokens?) {}
}
