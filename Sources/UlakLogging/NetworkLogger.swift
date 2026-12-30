import Foundation
import OSLog
import UlakCore

/// An opt-in observer that records a request ID, attempt, method, duration, and status or failure category.
public struct NetworkLogger: Observer {
    private let sink: @Sendable (String) -> Void

    /// Sends each formatted record to a thread-safe destination supplied by the app.
    public init(sink: @escaping @Sendable (String) -> Void) {
        self.sink = sink
    }

    /// Writes public info records to the Ulak subsystem’s Network category in OSLog.
    public init() {
        let logger = Logger(subsystem: "Ulak", category: "Network")
        self.init { record in logger.info("\(record, privacy: .public)") }
    }

    /// Formats one attempt without URLs, headers, body bytes, or underlying errors.
    public func receive(_ event: RequestEvent) async {
        let outcome = switch event.outcome {
        case .status(let status): "status=\(status)"
        case .failure(let kind): "error=\(category(for: kind))"
        }
        let seconds = event.duration / .seconds(1)
        sink("requestID=\(event.requestID.uuidString) attempt=\(event.attempt) "
            + "method=\(event.method.rawValue) durationSeconds=\(seconds) \(outcome)")
    }

    private func category(for kind: UlakError.Kind) -> String {
        switch kind {
        case .authentication: "authentication"
        case .cancelled: "cancelled"
        case .connectivity: "connectivity"
        case .request: "request"
        case .encoding: "encoding"
        case .transport: "transport"
        case .security: "security"
        case .nonHTTPResponse: "nonHTTPResponse"
        case .decoding: "decoding"
        case .business: "business"
        case .file: "file"
        case .http: "http"
        }
    }
}
