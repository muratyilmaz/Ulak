import Foundation
import Testing
@testable import Ulak
import UlakCore

@Suite struct RetryTests {
    private let get = Endpoint<Int>.get("items")
    private let once = RetryPolicy.fixed(maxRetries: 1, delay: .zero)

    @Test func obsoleteRetryDatesUseTheInjectedFiftyYearWindow() {
        let now = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01 00:00:00 UTC
        func retry(_ value: String) -> Duration? {
            RetryDecision.delay(
                for: RetryContext(method: .get, outcome: .status(503), retryCount: 0, retryAfter: value),
                policy: .automatic, now: now, jitter: 1
            )
        }
        #expect(retry("Wednesday, 01-Jan-76 00:00:00 GMT") == .seconds(1_577_836_800))
        #expect(retry("Wednesday, 01-Jan-76 00:00:01 GMT") == .seconds(1))
        #expect(retry("Thursday, 01-Jan-26 00:00:12 GMT") == .seconds(12))
    }

    @Test func retryBudget() async throws {
        let methods: [HTTPMethod] = [.get, .head, .options, .post, .put, .patch, .delete]
        #expect(methods.filter { delay(method: $0) != nil } == [.get, .head, .options])
        #expect((100...599).filter { delay(outcome: .status($0)) != nil } == [408, 429, 500, 502, 503, 504])

        let script = AttemptScript([.status(503), .status(429), .status(503), .status(200)])
        let failure = await #expect(throws: UlakError.self) { try await script.pipeline().send(get) }
        #expect(failure?.statusCode == 503)
        #expect(script.requests.count == 3)
        #expect(script.delays == [.seconds(1), .seconds(2)])
        #expect(script.events.map(\.attempt) == [1, 2, 3])
        #expect(script.events.map(\.outcome) == [.status(503), .status(429), .status(503)])
        #expect(Set(script.events.map(\.requestID)).count == 1)
        #expect(script.transforms == 1)
    }

    @Test func retryAfterIsALowerBound() async throws {
        for value in ["9", "Thu, 01 Jan 1970 00:00:09 GMT"] {
            let script = AttemptScript([.status(429), .status(200)], headers: ["retry-after": value])
            let result = try? await script.pipeline().send(get)
            #expect(result == 7)
            #expect(script.delays == [.seconds(9)])
        }
        #expect(delay(retryAfter: "invalid") == .seconds(1))
        #expect(delay(retryAfter: "1", retryCount: 1) == .seconds(2))
        #expect(delay(retryAfter: String(repeating: "9", count: 40)) == nil)
        #expect(delay(jitter: 0.5) == .milliseconds(500))
        #expect(delay(retryCount: 1, jitter: 1.5) == .seconds(3))
    }

    @Test func transportAndPolicyBoundaries() async throws {
        let script = AttemptScript([.failure(.timedOut), .failure(.networkConnectionLost), .status(200)])
        let result = try? await script.pipeline().send(get)
        #expect(result == 7)
        #expect(script.delays == [.seconds(1), .seconds(2)])

        let custom = RetryPolicy.custom(maxRetries: 1) { context in
            context.outcome == .status(503) ? .seconds(4) : nil
        }
        #expect(delay(policy: custom) == .seconds(4))
        #expect(delay(retryAfter: "9", policy: custom) == .seconds(9))
        #expect(delay(retryCount: 1, policy: custom) == nil)
        #expect(delay(outcome: .status(502), policy: custom) == nil)
        #expect(delay(policy: .fixed(maxRetries: 2, delay: .seconds(3))) == .seconds(3))
        #expect(delay(retryCount: 1, policy: .exponentialBackoff(
            maxRetries: 2, initialDelay: .milliseconds(500), multiplier: 3
        )) == .milliseconds(1500))
        #expect(delay(retryCount: 2, policy: .exponentialBackoff(
            maxRetries: 3, initialDelay: .seconds(1), multiplier: .greatestFiniteMagnitude
        )) == nil)
        #expect(delay(policy: .fixed(maxRetries: .max, delay: .seconds(Int64.max))) == nil)
        #expect(delay(policy: .fixed(maxRetries: 1, delay: .seconds(-1))) == nil)
        #expect(delay(policy: .never) == nil)
        for kind: UlakError.Kind in [
            .business, .decoding, .cancelled, .security, .transport, .connectivity(.noInternet),
            .connectivity(.hostUnreachable)
        ] {
            #expect(delay(outcome: .failure(kind), policy: .custom(maxRetries: 1) { _ in .zero }) == nil)
        }
        #expect(delay(outcome: .status(401), policy: .custom(maxRetries: 1) { _ in .zero }) == nil)
    }

    @Test func serviceAndEndpointOverrides() async throws {
        let service = Service(path: "v1", defaults: .init(retry: once))
        let script = AttemptScript([.status(503), .status(503), .status(200), .status(503)])
        let pipeline = script.pipeline(defaults: .init(retry: .never))
        _ = await #expect(throws: UlakError.self) { try await pipeline.send(get) }
        let value = try? await pipeline.send(get.service(service))
        #expect(value == 7)
        _ = await #expect(throws: UlakError.self) { try await pipeline.send(get.service(service).retry(.never)) }
        #expect(script.delays == [.zero])
    }

    @Test func riskyReplayRequiresPermissionAndStableKey() async throws {
        let post = Endpoint<Int>.post("orders").body(.data(Data([1]))).retry(once)
        for endpoint in [
            post, post.allowReplay(true), post.idempotencyKey("op"),
            post.allowReplay(true).idempotencyKey(" "), post.allowReplay(true).idempotencyKey("op").retry(.automatic)
        ] {
            let script = AttemptScript([.status(503), .status(200)])
            _ = await #expect(throws: UlakError.self) { try await script.pipeline().send(endpoint) }
            #expect(script.requests.count == 1)
        }

        let script = AttemptScript([.status(503), .status(200)])
        let client = try Ulak(
            baseURL: script.baseURL,
            requestInterceptors: [ClosureRequestInterceptor { original in
                var request = original
                request.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key")
                return request
            }],
            protocolClass: StubProtocol.self
        )
        let value = try? await client.send(post.allowReplay(true).idempotencyKey("operation-1"))
        #expect(value == 7)
        #expect(script.requests.map { $0.value(forHTTPHeaderField: "Idempotency-Key") }
            == ["operation-1", "operation-1"])
    }

    @Test func adaptedRequestsCannotBypassReplayChecks() async throws {
        for mutateOn in [1, 2] {
            let script = AttemptScript([.status(503), .status(200)])
            let interceptor = ClosureRequestInterceptor { original in
                var request = original
                if script.requests.count + 1 == mutateOn { request.httpMethod = "POST" }
                return request
            }
            _ = await #expect(throws: UlakError.self) {
                try await script.pipeline(interceptors: [interceptor]).send(get)
            }
            #expect(script.requests.count == 1)
        }
        let script = AttemptScript([.status(200)])
        let rejected = ClosureRequestInterceptor { original in
            var request = original
            request.url = URL(string: "https://other.test")
            request.httpMethod = "PUT"
            return request
        }
        let failure = await #expect(throws: UlakError.self) {
            try await script.pipeline(interceptors: [rejected]).send(get)
        }
        #expect(failure?.kind == .security)
        #expect(script.events.first?.method == .put)
        #expect(script.requests.isEmpty)
    }

    @Test func changedPayloadCannotReuseKey() async throws {
        let script = AttemptScript([.status(503), .status(200)])
        let interceptor = ClosureRequestInterceptor { original in
            var request = original
            request.httpBody = Data(script.requests.isEmpty ? [1] : [2])
            return request
        }
        let endpoint = Endpoint<Int>.post("orders").allowReplay(true).idempotencyKey("op").retry(once)
        let failure = await #expect(throws: UlakError.self) {
            try await script.pipeline(interceptors: [interceptor]).send(endpoint)
        }
        #expect(failure?.kind == .invalidRequest)
        #expect(script.requests.count == 1)
    }

    @Test func noRetryAfterBusinessOrDecodingFailure() async throws {
        struct Rejected: Error {}
        let script = AttemptScript([.status(200), .status(200)])
        let failure = await #expect(throws: UlakError.self) {
            try await script.pipeline().send(get.responseRules(.init(validate: { _ in throw Rejected() })))
        }
        #expect(failure?.kind == .business)
        #expect(script.requests.count == 1)
        let invalid = await #expect(throws: UlakError.self) {
            try await script.pipeline().send(Endpoint<Bool>.get("items"))
        }
        #expect(invalid?.kind == .decoding)
        #expect(script.requests.count == 2)
    }

    @Test func cancellationDuringSleep() async throws {
        let script = AttemptScript([.status(503), .status(200)])
        let (waiting, signal) = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            defer { signal.finish() }
            return try await script.pipeline(sleep: { _ in
                signal.yield()
                try await Task.sleep(for: .seconds(60))
            }).send(get)
        }
        for await _ in waiting { task.cancel(); break }
        let failure = await #expect(throws: UlakError.self) { try await task.value }
        #expect(failure?.kind == .cancelled)
        #expect(script.requests.count == 1)
    }

    private func delay(
        method: HTTPMethod = .get, outcome: RequestEvent.Outcome = .status(503),
        retryAfter: String? = nil, retryCount: Int = 0, policy: RetryPolicy = .automatic, jitter: Double = 1
    ) -> Duration? {
        RetryDecision.delay(
            for: RetryContext(method: method, outcome: outcome, retryCount: retryCount, retryAfter: retryAfter),
            policy: policy, now: Date(timeIntervalSince1970: 0), jitter: jitter
        )
    }
}
