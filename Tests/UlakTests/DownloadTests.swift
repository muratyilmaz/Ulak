import Foundation
import Testing
import Ulak
import UlakCore
import os

@Suite struct DownloadTests {
    private enum Rejected: Error { case denied }
    private let pdf = DownloadEndpoint(.get("report"), contentTypes: ["application/pdf"])

    private actor Storage: TokenStorage {
        var tokens: Tokens? = Tokens(access: "old", refresh: "r")
        func load() -> Tokens? { tokens }
        func save(_ value: Tokens?) { tokens = value }
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test(arguments: [204, 205, 206])
    func missingOrPartialResponsesCannotPublishFiles(status: Int) async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("report.pdf")
        let stub = StubProtocol.Scenario(headers: ["Content-Type": "application/pdf"]) { _ in
            (status, status == 206 ? Data([42]) : Data())
        }
        defer { stub.remove() }
        let client = try Ulak(baseURL: stub.baseURL, protocolClass: StubProtocol.self)
        let error = await #expect(throws: UlakError.self) { try await client.download(pdf, to: destination) }
        #expect(error?.kind == .file)
        #expect(error?.statusCode == status)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test(arguments: [401, 503])
    func brokenStagingDirectoryStopsReplay(status: Int) async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("report.pdf")
        let stub = StubProtocol.Scenario(headers: ["Content-Type": "application/pdf"]) { _ in (status, Data([1])) }
        defer { stub.remove() }
        let client = try Ulak(
            baseURL: stub.baseURL,
            observers: [ClosureObserver { event in
                guard event.attempt == 1 else { return }
                do {
                    let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    let staging = try #require(entries.first)
                    try FileManager.default.removeItem(at: staging)
                    try Data().write(to: URL(fileURLWithPath: staging.path, isDirectory: false))
                } catch { Issue.record(error) }
            }],
            authentication: Authentication(storage: Storage(), refresh: { _ in Tokens(access: "next", refresh: "r") }),
            protocolClass: StubProtocol.self
        )
        let endpoint = DownloadEndpoint(
            .get("report").auth(.required).retry(.fixed(maxRetries: 1, delay: .zero)), contentTypes: ["application/pdf"]
        )
        let error = await #expect(throws: UlakError.self) { try await client.download(endpoint, to: destination) }
        #expect(error?.kind == .file)
        #expect(stub.requests.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func verifiedDestination() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("report.pdf")
        let bytes = Data("%PDF-test".utf8)
        let stub = StubProtocol.Scenario(headers: ["Content-Type": "Application/PDF; version=1.7"]) { _ in (200, bytes) }
        defer { stub.remove() }
        let client: any HTTPClient = try Ulak(
            baseURL: stub.baseURL, responseInterceptors: [ClosureResponseInterceptor { _ in throw Rejected.denied }],
            protocolClass: StubProtocol.self
        )
        let progress = OSAllocatedUnfairLock(initialState: [TransferProgress]())
        let endpoint = DownloadEndpoint(.get("report"), contentTypes: ["application/pdf"]) { url, response in
            #expect(response.statusCode == 200)
            #expect((try? Data(contentsOf: url)) == bytes)
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
        let saved = try? await client.download(endpoint, to: destination) { event in
            progress.withLock { $0.append(event) }
        }
        #expect(saved == destination)
        #expect(try Data(contentsOf: destination) == bytes)
        let events = progress.withLock { $0 }
        #expect(events.first?.bytesTransferred == 0)
        #expect(events.last?.bytesTransferred == 9)
        #expect(events.last?.fractionCompleted == nil)

        let original = Data("original".utf8)
        try original.write(to: destination)
        let conflict = await #expect(throws: UlakError.self) { try await client.download(pdf, to: destination) }
        #expect(conflict?.kind == .file)
        #expect(try Data(contentsOf: destination) == original)
        #expect(stub.requests.count == 1)

        let other = directory.appendingPathComponent("racing.pdf")
        let racing = DownloadEndpoint(.get("report"), contentTypes: ["application/pdf"]) { _, _ in
            try original.write(to: other)
        }
        let collision = await #expect(throws: UlakError.self) { try await client.download(racing, to: other) }
        #expect(collision?.kind == .file)
        #expect(try Data(contentsOf: other) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == ["racing.pdf", "report.pdf"])
    }

    @Test func onlyMapsUnexpectedJSONAndLimitsErrorBodies() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("report.pdf")
        let errorBody = Data(#"{"success":false}"#.utf8)
        let stub = StubProtocol.Scenario(headers: ["Content-Type": "application/problem+json; charset=utf-8"]) {
            $0.url?.lastPathComponent == "missing" ? (404, Data(repeating: 32, count: 200_000)) : (200, errorBody)
        }
        defer { stub.remove() }
        let client = try Ulak(
            baseURL: stub.baseURL,
            defaults: .init(responseRules: .init(mapError: { response in
                if response.status == 200 { #expect(response.data == errorBody) }
                else { #expect(response.data.count == 65_536) }
                return Rejected.denied
            })), protocolClass: StubProtocol.self
        )
        let json = await #expect(throws: UlakError.self) { try await client.download(pdf, to: destination) }
        #expect(json?.kind == .business)
        #expect(json?.statusCode == 200)
        #expect(json?.detail(as: Rejected.self) == .denied)
        #expect(json?.responseData == errorBody)
        let missing = DownloadEndpoint(.get("missing"), contentTypes: ["application/problem+json"])
        let failure = await #expect(throws: UlakError.self) { try await client.download(missing, to: destination) }
        #expect(failure?.kind == .file)
        #expect(failure?.statusCode == 404)
        #expect(failure?.detail(as: Rejected.self) == .denied)
        #expect(failure?.responseData?.count == 65_536)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func validationAndCancellationCleanUpBeforeReturning() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("report.pdf")
        let stub = StubProtocol.Scenario(headers: ["Content-Type": "text/plain"]) { _ in (200, Data([42])) }
        defer { stub.remove() }
        let client = try Ulak(baseURL: stub.baseURL, protocolClass: StubProtocol.self)
        let wrong = await #expect(throws: UlakError.self) { try await client.download(pdf, to: destination) }
        #expect(wrong?.kind == .file)
        #expect(wrong?.statusCode == 200)
        let temporary = OSAllocatedUnfairLock(initialState: [URL]())
        let invalid = DownloadEndpoint(.get("report"), contentTypes: ["text/plain"]) { url, _ in
            temporary.withLock { $0.append(url) }
            throw Rejected.denied
        }
        let rejected = await #expect(throws: UlakError.self) { try await client.download(invalid, to: destination) }
        #expect(rejected?.kind == .business)
        #expect(rejected?.detail(as: Rejected.self) == .denied)
        let cancel = DownloadEndpoint(.get("report"), contentTypes: ["text/plain"]) { url, _ in
            temporary.withLock { $0.append(url) }
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let task = Task { try await client.download(cancel, to: destination) }
        let cancelled = await #expect(throws: UlakError.self) { try await task.value }
        #expect(cancelled?.isCancelled == true)
        let files = temporary.withLock { $0 }
        #expect(files.count == 2)
        for url in files { #expect(!FileManager.default.fileExists(atPath: url.path)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func expectedJSONUsesValidatorAndHonorsCancellationInAuthenticatedTask() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("report.json")
        let json = Data(#"{"success":true}"#.utf8)
        let stub = StubProtocol.Scenario(headers: ["Content-Type": "application/json"]) { _ in (200, json) }
        defer { stub.remove() }
        let client = try Ulak(
            baseURL: stub.baseURL, authentication: Authentication(storage: Storage(), refresh: { $0 }),
            protocolClass: StubProtocol.self
        )
        let endpoint = DownloadEndpoint(.get("report").auth(.required), contentTypes: ["application/json"]) { url, _ in
            #expect((try? Data(contentsOf: url)) == json)
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let cancelled = await #expect(throws: UlakError.self) { try await client.download(endpoint, to: destination) }
        #expect(cancelled?.isCancelled == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func replaysWithFreshAuthorizationAndStopsOnTLSFailure() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("report.pdf")
        let pending = OSAllocatedUnfairLock(initialState: [401, 503, 200])
        let stub = StubProtocol.Scenario(headers: ["Content-Type": "application/pdf", "Content-Length": "1"]) { _ in
            guard let status = pending.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else {
                throw URLError(.serverCertificateUntrusted)
            }
            return (status, Data([7]))
        }
        defer { stub.remove() }
        let client = try Ulak(
            baseURL: stub.baseURL, authentication: Authentication(storage: Storage(), refresh: { _ in
                Tokens(access: "new", refresh: "r")
            }), protocolClass: StubProtocol.self
        )
        let endpoint = DownloadEndpoint(
            .get("report").auth(.required).retry(.fixed(maxRetries: 1, delay: .zero)), contentTypes: ["application/pdf"]
        )
        let progress = OSAllocatedUnfairLock(initialState: [TransferProgress]())
        _ = try await client.download(endpoint, to: destination) { event in progress.withLock { $0.append(event) } }
        #expect(stub.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer old", "Bearer new", "Bearer new"])
        let events = progress.withLock { $0 }
        #expect(events.filter { $0.bytesTransferred == 0 }.map(\.attempt) == [1, 2, 3])
        #expect(events.last?.fractionCompleted == 1)
        try FileManager.default.removeItem(at: destination)
        let tls = await #expect(throws: UlakError.self) { try await client.download(endpoint, to: destination) }
        #expect(tls?.kind == .security)
        #expect(stub.requests.count == 4)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }
}
