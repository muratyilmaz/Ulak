import Foundation
import UlakCore

/// A controllable network path monitor for feature tests and previews.
public actor MockConnectivity: ConnectivityMonitoring {
    /// The latest simulated path state.
    public private(set) var currentStatus: ConnectivityStatus
    private var subscribers: [UUID: AsyncStream<ConnectivityStatus>.Continuation] = [:]

    /// Creates a monitor with an initial status that defaults to unknown.
    public init(_ status: ConnectivityStatus = .unknown) {
        currentStatus = status
    }

    deinit {
        for subscriber in subscribers.values { subscriber.finish() }
    }

    /// Publishes a status change to every subscriber, suppressing duplicate states.
    public func set(_ status: ConnectivityStatus) {
        guard currentStatus != status else { return }
        currentStatus = status
        for subscriber in subscribers.values { subscriber.yield(status) }
    }

    /// Returns an independent stream with an initial value and the most recent change.
    public func updates() -> AsyncStream<ConnectivityStatus> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<ConnectivityStatus>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        subscribers[id] = continuation
        continuation.yield(currentStatus)
        return stream
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }
}
