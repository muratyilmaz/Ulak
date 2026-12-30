import Foundation
import Testing
@testable import Ulak
import UlakCore

@Suite struct SecurityTests {
    private let baseURL = URL(string: "https://api.ulak.test")!
    private let host = "api.ulak.test"

    @Test(arguments: [307, 308])
    func redirectsRequireSafeBodylessRequestsAndPreserveAuthorization(status: Int) async throws {
        let scope = try TargetScope(baseURL: baseURL, service: nil)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let response = HTTPURLResponse(url: baseURL, statusCode: status, httpVersion: nil, headerFields: nil)!
        var original = URLRequest(url: baseURL)
        original.setValue("Bearer original", forHTTPHeaderField: "Authorization")
        var safe = original
        safe.url = baseURL.appendingPathComponent("redirect")
        var post = safe
        post.httpMethod = "POST"
        var body = safe
        body.httpBody = Data([1])
        var stream = safe
        stream.httpBodyStream = InputStream(data: Data([1]))
        var dropped = safe
        dropped.setValue(nil, forHTTPHeaderField: "Authorization")
        var replaced = safe
        replaced.setValue("Bearer other", forHTTPHeaderField: "Authorization")
        for proposed in [post, body, stream, dropped, replaced] {
            let delegate = SessionDelegate(scope: scope, pins: [])
            var source = original
            source.httpMethod = proposed.httpMethod
            let forwarded = await delegate.urlSession(
                session, task: session.dataTask(with: source), willPerformHTTPRedirection: response, newRequest: proposed
            )
            #expect(forwarded == nil)
            #expect(delegate.securityFailure?.kind == .security)
        }
        let delegate = SessionDelegate(scope: scope, pins: [])
        let forwarded = await delegate.urlSession(
            session, task: session.dataTask(with: original), willPerformHTTPRedirection: response, newRequest: safe
        )
        #expect(forwarded == safe)
        #expect(delegate.securityFailure == nil)
    }

    @Test func trustAndTarget() async throws {
        let fixtures = try TrustFixtures()
        defer { fixtures.remove() }
        let pins = try CertificatePins(host: host.uppercased(), names: ["current", "next"], bundle: fixtures.bundle)
        let scope = try TargetScope(baseURL: baseURL, service: Service(path: "/v1/"))
        let delegate = SessionDelegate(scope: scope, pins: [pins])
        for name in ["current", "next"] {
            try delegate.validateLeaf(fixtures.data(name), host: host)
        }
        let reissued = try fixtures.data("wrong-leaf")
        #expect(throws: UlakError.self) { try delegate.validateLeaf(reissued, host: host) }
        try delegate.validateLeaf(reissued, host: "sub." + host)

        let badPaths = [
            "/v10/orders", "/v1/../private", "/v1/%2e./private", "/v1/%252e%252e/private",
            "/v1/..%2Fprivate", "/v1/..%5Cprivate", "/v1%2F..%2Fprivate", "/other"
        ]
        var blockedPaths: [String] = []
        for path in badPaths {
            do {
                try scope.validate(URLRequest(url: URL(string: baseURL.absoluteString + path)!))
            } catch {
                #expect(error.kind == .security)
                blockedPaths.append(path)
            }
        }
        #expect(blockedPaths.contains("/v10/orders"))
        #expect(blockedPaths.contains("/v1/../private"))
        #expect(blockedPaths == badPaths)

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let source = baseURL.appendingPathComponent("v1/orders")
        let task = session.dataTask(with: source)
        let response = HTTPURLResponse(url: source, statusCode: 307, httpVersion: nil, headerFields: nil)!
        var redirectedSecrets: [String] = []
        for target in [
            "https://api.ulak.test:443/v1/items", "http://api.ulak.test/v1/orders",
            "https://api.ulak.test:8443/v1/orders", "https://third.test/v1/orders",
            "https://api.ulak.test/v10/orders"
        ] {
            let redirect = SessionDelegate(scope: scope, pins: [pins])
            var proposed = URLRequest(url: URL(string: target)!)
            proposed.setValue("secret", forHTTPHeaderField: "Authorization")
            let forwarded = await redirect.urlSession(
                session, task: task, willPerformHTTPRedirection: response, newRequest: proposed
            )
            if target.hasSuffix("/items") {
                #expect(forwarded == proposed)
                #expect(redirect.securityFailure == nil)
            } else {
                if let secret = forwarded?.value(forHTTPHeaderField: "Authorization") {
                    redirectedSecrets.append(secret)
                }
                #expect(forwarded == nil)
                #expect(redirect.securityFailure?.kind == .security)
                #expect(redirect.failure(for: URLError(.cancelled)).kind == .security)
            }
        }
        #expect(redirectedSecrets.isEmpty)

        var configurationFailures: [String] = []
        for name in ["empty", "missing", "malformed"] {
            do {
                _ = try CertificatePins(host: host, names: name == "empty" ? [] : ["current", name], bundle: fixtures.bundle)
            } catch {
                #expect(error.kind == .security)
                configurationFailures.append(name)
            }
        }
        #expect(configurationFailures == ["empty", "missing", "malformed"])
        _ = try CertificatePins(host: host, names: ["current.der"], bundle: fixtures.bundle)
        for invalid in ["", "*.ulak.test", "api.ulak.test:443", "api.ulak.test/v1"] {
            #expect(throws: UlakError.self) {
                try CertificatePins(host: invalid, names: ["current"], bundle: fixtures.bundle)
            }
        }
    }

    @Test(.disabled(if: try TrustFixtures.trustServiceUnavailable(), "macOS trust service unavailable (-26276)"))
    func evaluatesSystemTrustBeforePins() throws {
        let fixtures = try TrustFixtures()
        defer { fixtures.remove() }
        let pins = try CertificatePins(host: host, names: ["current", "next"], bundle: fixtures.bundle)
        let scope = try TargetScope(baseURL: baseURL, service: nil)
        let delegate = SessionDelegate(scope: scope, pins: [pins])
        var acceptedLeaves: [String] = []
        var rejected: [String] = []
        for name in ["current", "next", "untrusted", "wrong-host", "wrong-leaf", "expired"] {
            let trust = try fixtures.trust(name)
            do {
                try delegate.evaluate(trust, host: name == "wrong-host" ? "other.test" : host)
                acceptedLeaves.append(name)
            } catch {
                #expect(error.kind == .security)
                rejected.append(name)
            }
        }
        #expect(acceptedLeaves == ["current", "next"])
        #expect(rejected.contains("untrusted"))
        #expect(rejected.contains("wrong-host"))
        #expect(rejected.contains("wrong-leaf"))
        #expect(rejected.contains("expired"))
    }

    @Test(.disabled(if: try TrustFixtures.trustServiceUnavailable(), "macOS trust service unavailable (-26276)"))
    func unpinnedHostsStillRequireSystemTrust() throws {
        let fixtures = try TrustFixtures()
        defer { fixtures.remove() }
        let pins = try CertificatePins(host: host, names: ["current"], bundle: fixtures.bundle)
        let subdomain = "sub." + host
        let scope = try TargetScope(baseURL: URL(string: "https://" + subdomain)!, service: nil)
        let delegate = SessionDelegate(scope: scope, pins: [pins])
        try delegate.evaluate(fixtures.trust("wrong-leaf"), host: subdomain)
        for name in ["expired", "untrusted"] {
            let trust = try fixtures.trust(name)
            #expect(throws: UlakError.self) { try delegate.evaluate(trust, host: subdomain) }
        }
        let valid = try fixtures.trust("current")
        #expect(throws: UlakError.self) { try delegate.evaluate(valid, host: "other.test") }
    }

    @Test func validatesBeforeSendingAndClassifiesTLSFailures() async throws {
        let stub = StubProtocol.Scenario { _ in throw URLError(.serverCertificateUntrusted) }
        defer { stub.remove() }
        let client = try Ulak(baseURL: stub.baseURL.appendingPathComponent("api"), protocolClass: StubProtocol.self)
        let service = Service(path: "/v1")
        for call in [
            Endpoint<EmptyResponse>.get("../private").service(service),
            .get("orders").service(service).header("Host", "other.test")
        ] {
            let error = await #expect(throws: UlakError.self) { try await client.send(call) }
            #expect(error?.kind == .security)
        }
        #expect(stub.requests.isEmpty)
        let error = await #expect(throws: UlakError.self) {
            try await client.send(Endpoint<EmptyResponse>.get("orders").service(service))
        }
        #expect(error?.kind == .security)
        #expect(stub.requests.count == 1)
    }
}
