import Foundation
import os
@testable import Ulak
import UlakCore

final class AttemptScript: Sendable {
    enum Step: Sendable {
        case status(Int)
        case failure(URLError.Code)
    }

    private let stub: StubProtocol.Scenario
    private let waits = OSAllocatedUnfairLock(initialState: [Duration]())
    private let observations = OSAllocatedUnfairLock(initialState: [RequestEvent]())
    private let transformations = OSAllocatedUnfairLock(initialState: 0)

    init(_ steps: [Step], headers: [String: String] = [:]) {
        let pending = OSAllocatedUnfairLock(initialState: steps[...])
        stub = StubProtocol.Scenario(headers: headers) { _ in
            switch pending.withLock({ $0.popFirst() }) {
            case .status(let status): return (status, Data("7".utf8))
            case .failure(let code): throw URLError(code)
            case nil: throw URLError(.badServerResponse)
            }
        }
    }

    deinit { stub.remove() }

    var baseURL: URL { stub.baseURL }
    var requests: [URLRequest] { stub.requests }
    var delays: [Duration] { waits.withLock { $0 } }
    var events: [RequestEvent] { observations.withLock { $0 } }
    var transforms: Int { transformations.withLock { $0 } }

    func pipeline(
        defaults: RequestOptions = .init(), interceptors: [any RequestInterceptor] = [],
        authentication: Authentication? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try Task.checkCancellation() }
    ) -> Pipeline {
        Pipeline(
            builder: RequestBuilder(baseURL: baseURL, defaults: defaults),
            sessions: Sessions(protocolClass: StubProtocol.self),
            pins: [], requestInterceptors: interceptors,
            responseInterceptors: [ClosureResponseInterceptor { response in
                self.transformations.withLock { $0 += 1 }
                return response.data
            }],
            observers: [ClosureObserver { event in self.observations.withLock { $0.append(event) } }],
            retryTiming: RetryTiming(now: { Date(timeIntervalSince1970: 0) }, jitter: { 1 }) { delay in
                self.waits.withLock { $0.append(delay) }
                try await sleep(delay)
            }
        ).authenticating(authentication)
    }
}
