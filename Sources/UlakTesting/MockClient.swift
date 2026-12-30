import Foundation
import UlakCore

/// An isolated HTTP client that consumes queued results without network traffic.
///
/// Matches by service path, method, endpoint path, ordered query items, and response type.
/// Headers and bodies do not participate in matching.
public actor MockClient: HTTPClient {
    /// The simulated path monitor. Changing its state leaves queued results intact.
    public nonisolated let connectivity: any ConnectivityMonitoring
    private var responses: [Key: [any Sendable]] = [:]
    private var downloads: [Key: [URL]] = [:]

    /// Creates an empty queue with a new or caller-supplied monitor.
    public init(connectivity: MockConnectivity = MockConnectivity()) {
        self.connectivity = connectivity
    }

    /// Enqueues a one-use result with an optional cancellable delay for a send or upload.
    public func stub<R>(
        _ endpoint: Endpoint<R>, result: Result<R, UlakError>, delay: Duration = .zero
    ) {
        // An unencodable request has no key. Sending it reports the encoding error.
        guard let key = try? Key(endpoint) else { return }
        responses[key, default: []].append(Stub(result: result, delay: delay))
    }

    /// Queues a local file to copy on the next matching download.
    public func stubDownload(_ endpoint: DownloadEndpoint, file: URL) {
        guard let key = try? Key(endpoint.request) else { return }
        downloads[key, default: []].append(file)
    }

    /// Consumes the first matching result or throws a missing-stub error.
    public func send<R>(_ endpoint: Endpoint<R>) async throws(UlakError) -> R {
        guard !Task.isCancelled else { throw UlakError(.cancelled) }
        let key = try Key(endpoint)
        guard let stub = responses[key]?.first as? Stub<R> else {
            throw UlakError(.request(.missingStub))
        }
        responses[key]?.removeFirst()
        if responses[key]?.isEmpty == true { responses[key] = nil }

        if stub.delay > .zero {
            do { try await Task.sleep(for: stub.delay) }
            catch { throw UlakError(.cancelled) }
        }
        guard !Task.isCancelled else { throw UlakError(.cancelled) }
        return try stub.result.get()
    }

    /// Consumes a send stub without simulating upload byte counts.
    public func upload<R>(
        _ endpoint: Endpoint<R>, progress: (@Sendable (TransferProgress) -> Void)?
    ) async throws(UlakError) -> R {
        try await send(endpoint)
    }

    /// Copies a queued local file to an unused destination without running server response validation.
    public func download(
        _ endpoint: DownloadEndpoint, to destination: URL, progress: (@Sendable (TransferProgress) -> Void)?
    ) async throws(UlakError) -> URL {
        guard !Task.isCancelled else { throw UlakError(.cancelled) }
        let key = try Key(endpoint.request)
        guard let source = downloads[key]?.first else { throw UlakError(.request(.missingStub)) }
        downloads[key]?.removeFirst()
        if downloads[key]?.isEmpty == true { downloads[key] = nil }

        let manager = FileManager.default
        guard source.isFileURL, destination.isFileURL, !destination.hasDirectoryPath,
              !source.path.contains("\0"), !destination.path.contains("\0"),
              !manager.fileExists(atPath: destination.path) else { throw UlakError(.file) }
        let directory = destination.deletingLastPathComponent()
            .appendingPathComponent(".ulak-mock-" + UUID().uuidString, isDirectory: true)
        do {
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { throw UlakError(.file) }
            try manager.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: directory) }
            let copy = directory.appendingPathComponent("download")
            try manager.copyItem(at: source, to: copy)
            if let size = values.fileSize {
                progress?(TransferProgress(attempt: 1, bytesTransferred: Int64(size), totalBytes: Int64(size)))
            }
            guard !Task.isCancelled else { throw UlakError(.cancelled) }
            try manager.moveItem(at: copy, to: destination)
            return destination
        } catch let error as UlakError {
            throw error
        } catch {
            throw UlakError(.file, underlyingError: error)
        }
    }

    private struct Stub<R: Sendable>: Sendable {
        let result: Result<R, UlakError>
        let delay: Duration
    }

    private struct Key: Hashable {
        let service: String?
        let method: HTTPMethod
        let path: String
        let query: [URLQueryItem]
        let response: ObjectIdentifier

        init<R>(_ endpoint: Endpoint<R>) throws(UlakError) {
            service = endpoint.selectedService?.path
            method = endpoint.method
            path = endpoint.path
            response = ObjectIdentifier(R.self)
            let encoder = endpoint.resolvedOptions(defaults: .init()).encoder?() ?? JSONEncoder()
            do { query = try QueryEncoding.items(endpoint.queries, encoder: encoder) }
            catch { throw UlakError(.encoding, underlyingError: error) }
        }
    }
}
