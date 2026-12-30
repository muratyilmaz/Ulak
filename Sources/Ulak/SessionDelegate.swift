import Foundation
import Security
import UlakCore
import os

// One delegate per task keeps the original service scope and rejection local to that attempt.
final class SessionDelegate: NSObject, URLSessionDownloadDelegate {
    private let scope: TargetScope
    private let cache: CachePolicy
    private let progress: (@Sendable (TransferProgress) -> Void)?
    private let attempt: Int
    private let pins: [CertificatePins]
    private let rejection = OSAllocatedUnfairLock<UlakError?>(initialState: nil)

    init(
        scope: TargetScope, pins: [CertificatePins], cache: CachePolicy = .disabled,
        attempt: Int = 1, progress: (@Sendable (TransferProgress) -> Void)? = nil
    ) {
        self.attempt = attempt
        self.progress = progress
        self.cache = cache
        self.scope = scope
        self.pins = pins
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        guard !(task is URLSessionDownloadTask) else { return }
        progress?(.init(attempt: attempt, bytesTransferred: totalBytesSent, totalBytes: totalBytesExpectedToSend))
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        progress?(.init(attempt: attempt, bytesTransferred: totalBytesWritten, totalBytes: totalBytesExpectedToWrite))
    }

    private struct Download {
        let writer: DownloadWriter
        let task: URLSessionDownloadTask
        let continuation: CheckedContinuation<Result<URLResponse, UlakError>, Never>
        var staged: Result<Void, UlakError>?
    }

    private let download = OSAllocatedUnfairLock<Download?>(initialState: nil)

    // Use the delegate-based task because the async convenience API can suppress byte updates.
    func receive(
        _ request: URLRequest, from session: URLSession, into writer: DownloadWriter
    ) async throws(UlakError) -> URLResponse {
        let result: Result<URLResponse, UlakError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let task = session.downloadTask(with: request)
                task.delegate = self
                download.withLock { $0 = Download(writer: writer, task: task, continuation: continuation) }
                if Task.isCancelled { task.cancel() }
                else { task.resume() }
            }
        } onCancel: {
            self.download.withLock { $0?.task }?.cancel()
        }
        return try result.get()
    }

    // Foundation owns location only for the duration of this callback.
    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
    ) {
        guard let writer = download.withLock({ $0?.writer }) else { return }
        let staged = Result { () throws(UlakError) in try writer.stage(location) }
        download.withLock { $0?.staged = staged }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let transfer = download.withLock({ state in
            defer { state = nil }
            return state
        }) else { return }
        let result: Result<URLResponse, UlakError>
        if let error { result = .failure(failure(for: error)) }
        else if let response = task.response, let staged = transfer.staged {
            result = staged.map { response }
        } else {
            result = .failure(UlakError(.file))
        }
        transfer.continuation.resume(returning: result)
    }

    var securityFailure: UlakError? { rejection.withLock { $0 } }

    func failure(for error: any Error) -> UlakError {
        if let securityFailure { return securityFailure }
        if error is CancellationError { return UlakError(.cancelled, underlyingError: error) }
        let kind: UlakError.Kind = switch (error as? URLError)?.code {
        case .cancelled: .cancelled
        case .cannotCreateFile, .cannotOpenFile, .cannotCloseFile, .cannotWriteToFile, .cannotRemoveFile, .cannotMoveFile:
            .file
        case .notConnectedToInternet: .connectivity(.noInternet)
        case .timedOut: .connectivity(.timeout)
        case .networkConnectionLost: .connectivity(.connectionLost)
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: .connectivity(.hostUnreachable)
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
            .security
        default:
            .transport
        }
        return UlakError(kind, underlyingError: error)
    }

    func evaluate(_ trust: SecTrust, host: String) throws(UlakError) {
        // Keep the connection's policies and additionally require TLS for this exact host.
        var policies: CFArray?
        guard !host.isEmpty, SecTrustCopyPolicies(trust, &policies) == errSecSuccess,
              var requirements = policies as? [SecPolicy] else {
            throw UlakError(.security)
        }
        requirements.append(SecPolicyCreateSSL(true, host as CFString))
        guard SecTrustSetPolicies(trust, requirements as CFArray) == errSecSuccess else {
            throw UlakError(.security)
        }

        var failure: CFError?
        guard SecTrustEvaluateWithError(trust, &failure) else {
            throw UlakError(.security, underlyingError: failure)
        }

        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            throw UlakError(.security)
        }
        try validateLeaf(SecCertificateCopyData(leaf) as Data, host: host)
    }

    func validateLeaf(_ data: Data, host: String) throws(UlakError) {
        let matching = pins.filter { $0.host == host.lowercased() }
        guard !matching.isEmpty else { return }
        guard matching.contains(where: { $0.leaves.contains(data) }) else {
            throw UlakError(.security)
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            return (cache == .disabled ? .performDefaultHandling : .rejectProtectionSpace, nil)
        }
        guard space.host.lowercased() == scope.host, let trust = space.serverTrust else {
            rejection.withLock { $0 = UlakError(.security) }
            return (.cancelAuthenticationChallenge, nil)
        }
        do {
            try evaluate(trust, host: space.host)
            return (.useCredential, URLCredential(trust: trust))
        } catch {
            rejection.withLock { $0 = error }
            return (.cancelAuthenticationChallenge, nil)
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        do throws(UlakError) {
            try scope.validate(request)
            // Redirects do not pass through the pipeline's replay or token checks.
            guard let method = request.httpMethod.flatMap(HTTPMethod.init(rawValue:)),
                  RetryDecision.isSafe(method), request.httpBody == nil, request.httpBodyStream == nil,
                  !(task is URLSessionUploadTask) else {
                throw UlakError(.security)
            }
            if let authorization = task.originalRequest?.value(forHTTPHeaderField: "Authorization"),
               request.value(forHTTPHeaderField: "Authorization") != authorization {
                throw UlakError(.security)
            }
            if cache == .useProtocolCachePolicy {
                guard request.httpMethod == "GET",
                      request.value(forHTTPHeaderField: "Authorization") == nil,
                      request.value(forHTTPHeaderField: "Proxy-Authorization") == nil,
                      request.value(forHTTPHeaderField: "Cookie") == nil else {
                    throw UlakError(.security)
                }
            }
            return request
        } catch {
            rejection.withLock { $0 = error }
            return nil
        }
    }
}
