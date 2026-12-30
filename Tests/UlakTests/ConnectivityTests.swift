import Foundation
import Testing
import os
@testable import Ulak
import UlakCore

@Suite(.timeLimit(.minutes(1))) struct ConnectivityTests {
    @Test func independentSubscriptions() async throws {
        let paths = AsyncStream<ConnectivityStatus>.makeStream()
        defer { paths.continuation.finish() }
        let monitor = ConnectivityMonitor { paths.stream }
        let stub = StubProtocol.Scenario { _ in throw URLError(.notConnectedToInternet) }
        defer { stub.remove() }
        let client: any HTTPClient = try Ulak(
            baseURL: stub.baseURL, protocolClass: StubProtocol.self, connectivity: monitor
        )

        let first = await client.connectivity.updates()
        var second = await client.connectivity.updates().makeAsyncIterator()
        let observations = AsyncStream<ConnectivityStatus>.makeStream()
        let subscription = Task {
            for await status in first { observations.continuation.yield(status) }
            observations.continuation.finish()
        }
        var observed = observations.stream.makeAsyncIterator()
        #expect(await observed.next() == .unknown)
        #expect(await second.next() == .unknown)
        paths.continuation.yield(.offline)
        #expect(await observed.next() == .offline)
        #expect(await second.next() == .offline)
        #expect(await client.connectivity.currentStatus == .offline)
        subscription.cancel()
        await subscription.value
        #expect(await observed.next() == nil)

        let offline = try #require(await #expect(throws: UlakError.self) {
            try await client.send(Endpoint<EmptyResponse>.get("status"))
        })
        #expect(offline.kind == .connectivity(.noInternet))
        #expect(offline.isOffline)
        #expect(stub.requests.count == 1)

        var late = await client.connectivity.updates().makeAsyncIterator()
        #expect(await late.next() == .offline)
        paths.continuation.yield(.online)
        #expect(await second.next() == .online)
        #expect(await late.next() == .online)
        #expect(await client.connectivity.currentStatus == .online)
    }

    @Test func lazyMonitorLifetime() async {
        let starts = OSAllocatedUnfairLock(initialState: 0)
        let stopped = AsyncStream<Void>.makeStream()
        var monitor: ConnectivityMonitor? = ConnectivityMonitor {
            starts.withLock { $0 += 1 }
            return AsyncStream { continuation in
                continuation.onTermination = { _ in stopped.continuation.finish() }
            }
        }
        #expect(starts.withLock { $0 } == 0)
        #expect(await monitor?.currentStatus == .unknown)
        var stream = await monitor!.updates().makeAsyncIterator()
        #expect(starts.withLock { $0 } == 1)
        #expect(await stream.next() == .unknown)
        monitor = nil
        #expect(await stream.next() == nil)
        var termination = stopped.stream.makeAsyncIterator()
        #expect(await termination.next() == nil)
    }

    @Test func distinctFailures() throws {
        let scope = try TargetScope(baseURL: URL(string: "https://api.ulak.test")!, service: nil)
        let delegate = SessionDelegate(scope: scope, pins: [])
        let timeout = delegate.failure(for: URLError(.timedOut))
        #expect(timeout.isTimeout)
        #expect(!timeout.isOffline)
        #expect(timeout.detail(as: URLError.self)?.code == .timedOut)
        #expect(delegate.failure(for: URLError(.networkConnectionLost)).kind == .connectivity(.connectionLost))
        for code: URLError.Code in [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed] {
            #expect(delegate.failure(for: URLError(code)).kind == .connectivity(.hostUnreachable))
        }
        #expect(delegate.failure(for: URLError(.cancelled)).isCancelled)
        #expect(delegate.failure(for: CancellationError()).isCancelled)
        #expect(delegate.failure(for: URLError(.badServerResponse)).kind == .transport)
    }

    @Test func preCancelled() async throws {
        let stub = StubProtocol.Scenario { _ in (204, Data()) }
        defer { stub.remove() }
        let client = try Ulak(baseURL: stub.baseURL, protocolClass: StubProtocol.self)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await #expect(throws: UlakError.self) {
                try await client.send(Endpoint<EmptyResponse>.get("status"))
            }
        }.value
        #expect(cancelled?.isCancelled == true)
        #expect(stub.requests.isEmpty)
    }

    @Test func cancelsActiveAndWaitingRequests() async throws {
        let client = try Ulak(
            baseURL: URL(string: "https://waiting.ulak.test")!, protocolClass: WaitingProtocol.self
        )
        var events = WaitingProtocol.events.stream.makeAsyncIterator()
        for policy: ConnectivityPolicy in [.failFast, .waitForConnection] {
            let request = Task {
                await #expect(throws: UlakError.self) {
                    try await client.send(Endpoint<EmptyResponse>.get("status").connectivity(policy))
                }
            }
            #expect(await events.next() == .started)
            request.cancel()
            #expect(await request.value?.isCancelled == true)
            #expect(await events.next() == .stopped)
        }
    }

    @Test func policyResolutionAndSessionReuse() {
        let defaults = RequestOptions(connectivity: .waitForConnection)
        let endpoint = Endpoint<EmptyResponse>.get("status")
        #expect(endpoint.resolvedOptions(defaults: defaults).connectivity == .waitForConnection)
        let service = Service(path: "v1", defaults: .init(connectivity: .failFast))
        let scoped = endpoint.service(service)
        #expect(scoped.resolvedOptions(defaults: defaults).connectivity == .failFast)
        let waiting = scoped.connectivity(.waitForConnection)
        #expect(waiting.resolvedOptions(defaults: defaults).connectivity == .waitForConnection)

        let sessions = Sessions(protocolClass: nil)
        let fast = sessions.session(for: .failFast)
        let wait = sessions.session(for: .waitForConnection)
        #expect(fast !== wait)
        #expect(fast === sessions.session(for: .failFast))
        #expect(wait === sessions.session(for: .waitForConnection))
        #expect(!fast.configuration.waitsForConnectivity)
        #expect(wait.configuration.waitsForConnectivity)
    }
}

private final class WaitingProtocol: URLProtocol, @unchecked Sendable {
    enum Event { case started, stopped }
    static let events = AsyncStream<Event>.makeStream()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.events.continuation.yield(.started) }
    override func stopLoading() { Self.events.continuation.yield(.stopped) }
}
