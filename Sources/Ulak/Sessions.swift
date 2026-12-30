import Foundation
import UlakCore
import os

final class Sessions: Sendable {
    private struct Key: Hashable {
        let connectivity: ConnectivityPolicy
        let cache: CachePolicy
    }

    private let protocolClass: URLProtocol.Type?
    private let sessions = OSAllocatedUnfairLock(initialState: [Key: URLSession]())
    private let cache: URLCache
    private let directory: URL?

    init(protocolClass: URLProtocol.Type?, cacheCapacity: CacheCapacity = .init(memory: 4_194_304, disk: 0)) {
        self.protocolClass = protocolClass
        // Never share disk entries with another client, whose TLS pins may differ.
        directory = cacheCapacity.disk == 0 ? nil :
            FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        cache = PublicCache(memoryCapacity: cacheCapacity.memory, diskCapacity: cacheCapacity.disk, directory: directory)
    }

    func session(for policy: ConnectivityPolicy, cache policyCache: CachePolicy = .disabled) -> URLSession {
        let key = Key(connectivity: policy, cache: policyCache)
        return sessions.withLock { sessions in
            if let session = sessions[key] { return session }
            let enabled = policyCache == .useProtocolCachePolicy
            let configuration = enabled ? URLSessionConfiguration.default : URLSessionConfiguration.ephemeral
            configuration.urlCache = enabled ? cache : nil
            configuration.requestCachePolicy = enabled ? .useProtocolCachePolicy : .reloadIgnoringLocalCacheData
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.waitsForConnectivity = policy == .waitForConnection
            if let protocolClass {
                configuration.protocolClasses = [protocolClass]
            }
            let session = URLSession(configuration: configuration)
            sessions[key] = session
            return session
        }
    }

    func clearCache() {
        cache.removeAllCachedResponses()
    }

    deinit {
        for session in sessions.withLock({ Array($0.values) }) {
            session.finishTasksAndInvalidate()
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }
}

// data(for:) uses a completion handler and can bypass willCacheResponse.
// Enforce public-only writes at the URLCache boundary instead.
private final class PublicCache: URLCache, @unchecked Sendable {
    private func isPublic(_ cachedResponse: CachedURLResponse) -> Bool {
        guard let response = cachedResponse.response as? HTTPURLResponse,
              (200...299).contains(response.statusCode),
              response.value(forHTTPHeaderField: "Set-Cookie") == nil else { return false }
        let directives = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
        return !directives.contains("private") && !directives.contains("no-store")
    }

    override func storeCachedResponse(_ cachedResponse: CachedURLResponse, for dataTask: URLSessionDataTask) {
        guard isPublic(cachedResponse) else { return }
        super.storeCachedResponse(cachedResponse, for: dataTask)
    }

    override func storeCachedResponse(_ cachedResponse: CachedURLResponse, for request: URLRequest) {
        guard isPublic(cachedResponse) else { return }
        super.storeCachedResponse(cachedResponse, for: request)
    }
}
