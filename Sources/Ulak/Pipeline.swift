import Foundation
import UlakCore

struct Pipeline: Sendable {
    let builder: RequestBuilder
    let sessions: Sessions
    let pins: [CertificatePins]
    let requestInterceptors: [any RequestInterceptor]
    let responseInterceptors: [any ResponseInterceptor]
    let observers: [any Observer]
    var coordinator: RefreshCoordinator?
    var retryTiming = RetryTiming()
    var temporaryDirectory = FileManager.default.temporaryDirectory

    func authenticating(_ authentication: Authentication?) -> Self {
        guard let authentication else { return self }
        var copy = self
        // The original pipeline retains target validation, interceptors and TLS without auth recursion.
        copy.coordinator = RefreshCoordinator(authentication, clearCache: sessions.clearCache) { endpoint in
            try await self.send(endpoint.auth(.none).cache(.disabled))
        }
        return copy
    }

    func send<R>(
        _ endpoint: Endpoint<R>, progress: (@Sendable (TransferProgress) -> Void)? = nil
    ) async throws(UlakError) -> R {
        try await withSession(endpoint) { (options: RequestOptions) async throws(UlakError) in
            let raw = try await perform(endpoint, options: options, progress: progress)
            let result = try await transform(raw.response)
            guard !Task.isCancelled else { throw UlakError(.cancelled) }
            return try ResponseDecoder(resolvedOptions: options).decode(result, for: endpoint)
        }
    }

    func download(
        _ endpoint: DownloadEndpoint, to destination: URL, progress: (@Sendable (TransferProgress) -> Void)?
    ) async throws(UlakError) -> URL {
        guard !Task.isCancelled else { throw UlakError(.cancelled) }
        let writer = try DownloadWriter(destination: destination)
        defer { writer.cleanUp() }
        try await withSession(endpoint.request) { (options: RequestOptions) async throws(UlakError) in
            let raw = try await perform(endpoint.request, options: options, progress: progress, download: writer)
            try writer.validate(endpoint, response: raw.http, metadata: raw.response, rules: options.responseRules)
            guard !Task.isCancelled else { throw UlakError(.cancelled) }
        }
        // A cancelled session must still be able to veto publication after validation.
        return try writer.publish()
    }

    private func withSession<R, Output: Sendable>(
        _ endpoint: Endpoint<R>,
        operation: @escaping @Sendable (RequestOptions) async throws(UlakError) -> Output
    ) async throws(UlakError) -> Output {
        guard !Task.isCancelled else { throw UlakError(.cancelled) }
        let options = endpoint.resolvedOptions(defaults: builder.defaults)
        let mode = options.auth ?? .none
        guard mode != .none else { return try await operation(options) }
        guard endpoint.permitsServiceAuthentication else { throw UlakError(.security) }
        guard let coordinator else {
            if mode == .required { throw UlakError(.authentication) }
            return try await operation(options)
        }
        return try await coordinator.run { () async throws(UlakError) -> Output in
            try await operation(options)
        }
    }

    private struct RawResponse {
        let http: HTTPURLResponse
        let response: HTTPResponse
    }

    private func perform<R>(
        _ endpoint: Endpoint<R>, options: RequestOptions, progress: (@Sendable (TransferProgress) -> Void)?,
        download: DownloadWriter? = nil
    ) async throws(UlakError) -> RawResponse {
        guard !Task.isCancelled else { throw UlakError(.cancelled) }
        var request = try builder.build(endpoint, options: options)
        if download != nil, case .multipart = endpoint.requestBody { throw UlakError(.invalidRequest) }
        let multipart = try MultipartBody(endpoint.requestBody, directory: temporaryDirectory)
        defer { if let multipart { try? FileManager.default.removeItem(at: multipart.url) } }
        if let multipart {
            request.setValue(multipart.contentType, forHTTPHeaderField: "Content-Type")
        }

        let scope = try TargetScope(baseURL: builder.baseURL, service: endpoint.selectedService)
        return try await execute(
            request, endpoint: endpoint, scope: scope, options: options,
            multipart: multipart, progress: progress, download: download
        )
    }

    private func execute<R>(
        _ original: URLRequest, endpoint: Endpoint<R>, scope: TargetScope, options: RequestOptions,
        multipart: MultipartBody?, progress: (@Sendable (TransferProgress) -> Void)?, download: DownloadWriter?
    ) async throws(UlakError) -> RawResponse {
        let requestID = UUID()
        let policy = options.retry ?? .automatic
        let mode = options.auth ?? .none
        let strategy = options.authStrategy ?? .reactive
        var attempt = 0
        var retryCount = 0
        var unauthorizedAttempt: Int?
        var first: ReplayIdentity?

        while true {
            guard !Task.isCancelled else { throw UlakError(.cancelled) }
            attempt += 1
            let start = ContinuousClock.now
            var method = endpoint.method
            let result: Result<RawResponse, UlakError>
            let outcome: RequestEvent.Outcome
            var version: UInt64?
            var retryAfter: String?
            var replayable = false
            do throws(UlakError) {
                var prepared = original
                if mode != .none, let credential = try await coordinator?.credential(
                    for: mode, strategy: strategy, afterRefresh: unauthorizedAttempt == attempt - 1
                ) {
                    version = credential.version
                    prepared.setValue("Bearer " + credential.tokens.access, forHTTPHeaderField: "Authorization")
                }
                var request = try await adapt(prepared)
                let authorization = request.value(forHTTPHeaderField: "Authorization")
                if mode == .required {
                    guard let authorization, !authorization.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw UlakError(.authentication)
                    }
                }
                if authorization != prepared.value(forHTTPHeaderField: "Authorization") { version = nil }
                guard let adaptedMethod = request.httpMethod.flatMap(HTTPMethod.init(rawValue:)) else {
                    throw UlakError(.invalidRequest)
                }
                method = adaptedMethod
                try scope.validate(request)
                if let multipart {
                    guard request.httpBody == nil, request.httpBodyStream == nil,
                          request.value(forHTTPHeaderField: "Content-Type") == multipart.contentType else {
                        throw UlakError(.invalidRequest)
                    }
                }
                if let first {
                    try first.prepareReplay(&request)
                } else {
                    first = ReplayIdentity(original: original, adapted: &request)
                }
                replayable = canReplay(request, method: method, endpoint: endpoint)
                // The final request can carry identity even when no managed token was attached.
                let cache: CachePolicy = download == nil && multipart == nil && options.cache == .useProtocolCachePolicy
                    && options.auth == AuthMode.none && endpoint.method == .get && method == .get
                    && request.httpBody == nil && request.httpBodyStream == nil
                    && (request.allHTTPHeaderFields?.isEmpty ?? true)
                    ? .useProtocolCachePolicy : .disabled
                request.cachePolicy = cache == .disabled ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy
                let delegate = SessionDelegate(
                    scope: scope, pins: pins, cache: cache, attempt: attempt, progress: progress
                )
                progress?(.init(
                    attempt: attempt, bytesTransferred: 0,
                    totalBytes: download == nil ? multipart?.size ?? request.httpBody.map { Int64($0.count) } : nil
                ))
                let raw = try await load(
                    request, options: options, cache: cache, delegate: delegate, multipart: multipart, download: download
                )
                outcome = .status(raw.http.statusCode)
                retryAfter = raw.http.value(forHTTPHeaderField: "Retry-After")
                result = .success(raw)
            } catch {
                outcome = .failure(error.kind)
                result = .failure(error)
            }
            await observe(.init(
                requestID: requestID, attempt: attempt, method: method,
                duration: start.duration(to: .now), outcome: outcome
            ))
            guard !Task.isCancelled else { throw UlakError(.cancelled) }
            guard replayable, attempt < Int.max else { return try result.get() }
            if case .status(401) = outcome, strategy.reactsToUnauthorized,
               unauthorizedAttempt == nil, let version, let coordinator {
                try download?.discardAttempt()
                unauthorizedAttempt = attempt
                _ = try await coordinator.refresh(after: version)
                continue
            }
            if case .automatic = policy, !RetryDecision.isSafe(endpoint.method) { return try result.get() }
            let context = RetryContext(
                method: method, outcome: outcome, retryCount: retryCount, retryAfter: retryAfter
            )
            guard let delay = RetryDecision.delay(
                for: context, policy: policy, now: retryTiming.now(), jitter: retryTiming.jitter()
            ) else { return try result.get() }
            guard !Task.isCancelled else { throw UlakError(.cancelled) }
            try download?.discardAttempt()
            do {
                try await retryTiming.sleep(delay)
            } catch {
                throw UlakError(.cancelled, underlyingError: error)
            }
            retryCount += 1
        }
    }

    // Re-run interceptors for fresh credentials, but never replay a different operation.
    private struct ReplayIdentity {
        private static let field = "Idempotency-Key"
        private let method: String?
        private let url: URL?
        private let body: Data?
        private let key: String?

        init(original: URLRequest, adapted: inout URLRequest) {
            method = adapted.httpMethod
            url = adapted.url
            body = adapted.httpBody
            key = original.value(forHTTPHeaderField: Self.field) ?? adapted.value(forHTTPHeaderField: Self.field)
            adapted.setValue(key, forHTTPHeaderField: Self.field)
        }

        func prepareReplay(_ request: inout URLRequest) throws(UlakError) {
            guard request.httpMethod == method, request.url == url,
                  request.httpBodyStream == nil, request.httpBody == body else {
                throw UlakError(.invalidRequest)
            }
            request.setValue(key, forHTTPHeaderField: Self.field)
        }
    }

    private func canReplay<R>(_ request: URLRequest, method: HTTPMethod, endpoint: Endpoint<R>) -> Bool {
        guard request.httpBodyStream == nil else { return false }
        if RetryDecision.isSafe(endpoint.method), RetryDecision.isSafe(method) { return true }
        guard endpoint.allowsReplay, let key = endpoint.replayKey, !key.isEmpty,
              key.utf8.allSatisfy({ (33...126).contains($0) }) else { return false }
        return request.value(forHTTPHeaderField: "Idempotency-Key") == key
    }

    private func observe(_ event: RequestEvent) async {
        for observer in observers { await observer.receive(event) }
    }

    private func adapt(_ original: URLRequest) async throws(UlakError) -> URLRequest {
        var request = original
        for interceptor in requestInterceptors {
            guard !Task.isCancelled else { throw UlakError(.cancelled) }
            do {
                request = try await interceptor.adapt(request)
            } catch let error as UlakError {
                throw error
            } catch {
                throw UlakError(error is CancellationError ? .cancelled : .invalidRequest, underlyingError: error)
            }
        }
        return request
    }

    private func transform(_ original: HTTPResponse) async throws(UlakError) -> HTTPResponse {
        var response = original
        for interceptor in responseInterceptors {
            guard !Task.isCancelled else { throw UlakError(.cancelled) }
            do {
                let data = try await interceptor.transform(response)
                response = response.replacingData(data)
            } catch let error as UlakError {
                throw error
            } catch {
                throw UlakError(
                    error is CancellationError ? .cancelled : .business,
                    statusCode: original.status, responseData: original.data, underlyingError: error
                )
            }
        }
        return response
    }

    private func load(
        _ request: URLRequest, options: RequestOptions, cache: CachePolicy,
        delegate: SessionDelegate, multipart: MultipartBody?, download: DownloadWriter?
    ) async throws(UlakError) -> RawResponse {
        let data: Data
        let response: URLResponse
        let session = sessions.session(for: options.connectivity ?? .failFast, cache: cache)
        guard !Task.isCancelled else { throw UlakError(.cancelled) }
        do {
            if let download {
                response = try await delegate.receive(request, from: session, into: download)
                data = Data()
            } else if let multipart {
                (data, response) = try await session.upload(for: request, fromFile: multipart.url, delegate: delegate)
            } else {
                (data, response) = try await session.data(for: request, delegate: delegate)
            }
        } catch let failure as UlakError {
            throw delegate.securityFailure ?? failure
        } catch {
            throw delegate.failure(for: error)
        }
        // Returning nil from a redirect can finish successfully with the original 3xx.
        if let failure = delegate.securityFailure { throw failure }

        guard let http = response as? HTTPURLResponse else {
            throw UlakError(.nonHTTPResponse, responseData: data)
        }
        let headers = http.allHeaderFields.reduce(into: [String: String]()) { fields, entry in
            if let name = entry.key as? String {
                fields[name] = String(describing: entry.value)
            }
        }
        return RawResponse(http: http, response: HTTPResponse(status: http.statusCode, headers: headers, data: data))
    }
}
