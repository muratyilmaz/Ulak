import Foundation
import os

final class StubProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data)

    private static let scenarios = OSAllocatedUnfairLock(initialState: [String: Scenario]())

    /// A unique host keeps parallel tests' handlers and captured requests separate.
    final class Scenario: Sendable {
        private let host = UUID().uuidString.lowercased() + ".test"
        private let recorded = OSAllocatedUnfairLock(initialState: [URLRequest]())
        fileprivate let handler: Handler

        fileprivate let headers: [String: String]

        init(headers: [String: String] = [:], _ handler: @escaping Handler) {
            self.headers = headers
            self.handler = handler
            scenarios.withLock { $0[host] = self }
        }

        var baseURL: URL { URL(string: "https://" + host)! }
        var requests: [URLRequest] { recorded.withLock { $0 } }

        fileprivate func record(_ request: URLRequest) {
            recorded.withLock { $0.append(request) }
        }

        func remove() {
            scenarios.withLock { $0[host] = nil }
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            guard let url = request.url, let host = url.host,
                  let scenario = Self.scenarios.withLock({ $0[host] }) else {
                throw URLError(.badURL)
            }
            scenario.record(request)
            let (status, body) = try scenario.handler(request)
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: scenario.headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}
