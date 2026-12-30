import Foundation
import Network
import UlakCore

actor ConnectivityMonitor: ConnectivityMonitoring {
    private let source: @Sendable () -> AsyncStream<ConnectivityStatus>
    private var listener: Task<Void, Never>?
    private var status = ConnectivityStatus.unknown
    private var subscribers: [UUID: AsyncStream<ConnectivityStatus>.Continuation] = [:]

    init(source: @escaping @Sendable () -> AsyncStream<ConnectivityStatus> = networkPaths) {
        self.source = source
    }

    deinit {
        listener?.cancel()
        for subscriber in subscribers.values { subscriber.finish() }
    }

    var currentStatus: ConnectivityStatus {
        startIfNeeded()
        return status
    }

    func updates() -> AsyncStream<ConnectivityStatus> {
        startIfNeeded()
        let id = UUID()
        let (stream, continuation) = AsyncStream<ConnectivityStatus>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        subscribers[id] = continuation
        continuation.yield(status)
        return stream
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }

    private func startIfNeeded() {
        guard listener == nil else { return }
        let stream = source()
        listener = Task { [weak self] in
            for await value in stream {
                await self?.publish(value)
            }
        }
    }

    private func publish(_ value: ConnectivityStatus) {
        guard status != value else { return }
        status = value
        for subscriber in subscribers.values { subscriber.yield(value) }
    }

    private static func networkPaths() -> AsyncStream<ConnectivityStatus> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                continuation.yield(path.status == .satisfied ? .online : .offline)
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "Ulak.Connectivity"))
        }
    }
}
