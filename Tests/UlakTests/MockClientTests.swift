import Foundation
import Testing
import UlakCore
import UlakTesting

private extension UlakError {
    var isMissingStub: Bool { kind == .request(.missingStub) }
}

@Suite(.timeLimit(.minutes(1))) struct MockClientTests {
    private struct User: Decodable, Sendable { let id: Int }

    @Test func isolatedStubs() async throws {
        let mock = MockClient()
        let client: any HTTPClient = mock
        let user = Endpoint<User>.get("user").service(Service(path: "v1")).query("page", 1)
        let other = user.service(Service(path: "v2"))
        await mock.stub(user, result: .success(User(id: 7)))
        await mock.stub(other, result: .failure(UlakError(.connectivity(.noInternet))))

        let offline = await #expect(throws: UlakError.self) { try await client.send(other) }
        #expect(offline?.isOffline == true)
        for endpoint in [
            user.query("limit", 2),
            Endpoint<User>.post("user").service(Service(path: "v1")).query("page", 1),
            Endpoint<User>.get("users").service(Service(path: "v1")).query("page", 1)
        ] {
            let error = await #expect(throws: UlakError.self) { try await client.send(endpoint) }
            #expect(error?.isMissingStub == true)
        }
        let count = Endpoint<Int>.get("user").service(Service(path: "v1")).query("page", 1)
        let missing = await #expect(throws: UlakError.self) { try await client.send(count) }
        #expect(missing?.isMissingStub == true)
        #expect(try await client.send(user).id == 7)
        let exhausted = await #expect(throws: UlakError.self) { try await client.send(user) }
        #expect(exhausted?.isMissingStub == true)
    }

    @Test func queryValuesAndBodies() async throws {
        struct Filter: Encodable { let pageNumber: Int }
        let client = MockClient()
        let base = Endpoint<Int>.post("documents")
        let first = base.query(Filter(pageNumber: 1)).encoder {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            return encoder
        }
        let second = base.query(2) { [URLQueryItem(name: "page_number", value: String($0))] }
        await client.stub(first.body(.json("one")), result: .success(1))
        await client.stub(second, result: .success(2))
        await client.stub(first.body(.json("three")), result: .success(3))

        #expect(try await client.send(base.query("page_number", 2)) == 2)
        #expect(try await client.upload(first.body(.data(Data()))) == 1)
        #expect(try await client.send(base.query("page_number", 1)) == 3)
    }

    @Test func encodingFailureDoesNotConsumeAnotherStub() async throws {
        let mock = MockClient()
        let endpoint = Endpoint<Int>.get("example")
        let invalid = endpoint.query(42) { _ in throw CocoaError(.coderInvalidValue) }
        await mock.stub(invalid, result: .success(1))
        await mock.stub(endpoint, result: .success(2))
        let error = await #expect(throws: UlakError.self) { try await mock.send(invalid) }
        #expect(error?.kind == .encoding)
        #expect(try await mock.send(endpoint) == 2)
    }

    @Test func cancellationDuringDelay() async throws {
        let client = MockClient()
        let started = AsyncStream<Void>.makeStream()
        let endpoint = Endpoint<Int>.get("slow").query(1) { _ in
            started.continuation.yield()
            return []
        }
        await client.stub(.get("slow"), result: .success(1), delay: .seconds(10))
        let task = Task {
            defer { started.continuation.finish() }
            do { _ = try await client.send(endpoint) }
            catch { return error as? UlakError }
            return nil
        }
        var events = started.stream.makeAsyncIterator()
        try #require(await events.next() != nil)
        let start = ContinuousClock.now
        task.cancel()
        #expect(await task.value?.isCancelled == true)
        #expect(start.duration(to: .now) < .seconds(3))
    }

    @Test func downloadsCopyOnlyLocalFiles() async throws {
        let mock = MockClient()
        let endpoint = DownloadEndpoint(.get("report"), contentTypes: ["application/pdf"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source")
        let target = folder.appendingPathComponent("copy")
        let bytes = Data("report".utf8)
        try bytes.write(to: source)

        await mock.stubDownload(endpoint, file: source)
        #expect(try await mock.download(endpoint, to: target) == target)
        #expect(try Data(contentsOf: target) == bytes)
        #expect(try Data(contentsOf: source) == bytes)
        let missing = await #expect(throws: UlakError.self) { try await mock.download(endpoint, to: target) }
        #expect(missing?.isMissingStub == true)

        try Data("changed".utf8).write(to: source)
        await mock.stubDownload(endpoint, file: source)
        let collision = await #expect(throws: UlakError.self) { try await mock.download(endpoint, to: target) }
        #expect(collision?.kind == .file)
        #expect(try Data(contentsOf: target) == bytes)
        await mock.stubDownload(endpoint, file: URL(string: "https://example.invalid/report")!)
        let remote = await #expect(throws: UlakError.self) {
            try await mock.download(endpoint, to: folder.appendingPathComponent("remote"))
        }
        #expect(remote?.kind == .file)
        await mock.stubDownload(endpoint, file: source)
        let cancellation = Task {
            let destination = folder.appendingPathComponent("cancelled")
            do {
                _ = try await mock.download(endpoint, to: destination) { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            } catch { return error as? UlakError }
            return nil
        }
        #expect(await cancellation.value?.isCancelled == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["copy", "source"])
    }

    @Test func independentSubscribers() async {
        let monitor = MockConnectivity()
        let client: any HTTPClient = MockClient(connectivity: monitor)
        let first = await client.connectivity.updates()
        var second = await client.connectivity.updates().makeAsyncIterator()
        #expect(await second.next() == .unknown)
        let subscription = Task { for await _ in first {} }
        subscription.cancel()
        await subscription.value
        await monitor.set(.offline)
        #expect(await second.next() == .offline)
        #expect(await client.connectivity.currentStatus == .offline)
        var late = await client.connectivity.updates().makeAsyncIterator()
        #expect(await late.next() == .offline)
    }
}
