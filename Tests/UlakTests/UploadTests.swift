import Foundation
import Testing
import os
@testable import Ulak
import UlakCore

@Suite struct UploadTests {
    @Test func multipartProgress() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sourceBytes = Data(repeating: 0xFF, count: 180_000) + Data([0, 10, 13])
        try sourceBytes.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let bodies = OSAllocatedUnfairLock(initialState: [Data]())
        let stub = StubProtocol.Scenario { request in
            guard let stream = request.httpBodyStream else { throw URLError(.requestBodyStreamExhausted) }
            stream.open()
            defer { stream.close() }
            var body = Data()
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = stream.read(&buffer, maxLength: 8192)
                guard count >= 0 else { throw URLError(.cannotDecodeRawData) }
                guard count > 0 else { break }
                body.append(buffer, count: count)
            }
            let status = bodies.withLock { [body] in
                $0.append(body)
                return $0.count == 1 ? 503 : 200
            }
            return (status, Data("7".utf8))
        }
        defer { stub.remove() }
        let client: any HTTPClient = try Ulak(baseURL: stub.baseURL, protocolClass: StubProtocol.self)
        let endpoint = Endpoint<Int>.post("documents")
            .body(.multipart([
                .text(name: "id", value: "42"),
                .data(name: "front", data: Data([0, 255]), filename: "a.jpg", contentType: "image/jpeg"),
                .file(name: "back", url: source, filename: "b.jpg", contentType: "image/jpeg")
            ]))
            .allowReplay(true).idempotencyKey("document-42")
            .retry(.fixed(maxRetries: 1, delay: .zero))
        let events = OSAllocatedUnfairLock(initialState: [TransferProgress]())
        #expect(try await client.upload(endpoint) { value in events.withLock { $0.append(value) } } == 7)
        let resets = events.withLock { $0.filter { $0.bytesTransferred == 0 } }
        #expect(resets.map(\.attempt) == [1, 2])
        #expect(try await client.send(endpoint) == 7)
        let requests = stub.requests
        try #require(requests.count == 3)
        let prefix = "multipart/form-data; boundary="
        let headers = requests.compactMap { $0.value(forHTTPHeaderField: "Content-Type") }
        try #require(headers.count == 3 && headers.allSatisfy { $0.hasPrefix(prefix) })
        #expect(headers[0] == headers[1])
        #expect(headers[0] != headers[2])
        let received = bodies.withLock { $0 }
        try #require(received.count == 3)
        for index in received.indices {
            let boundary = headers[index].dropFirst(prefix.count)
            var expected = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"id\"\r\n\r\n42\r\n".utf8)
            expected += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"front\"; filename=\"a.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
            expected += Data([0, 255])
            expected += Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"back\"; filename=\"b.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
            expected += sourceBytes
            expected += Data("\r\n--\(boundary)--\r\n".utf8)
            #expect(received[index] == expected)
            #expect(resets.allSatisfy { $0.totalBytes == Int64(expected.count) })
        }
        #expect(try Data(contentsOf: source) == sourceBytes)
    }

    @Test func cleansUpAfterSuccessFailureAndCancellation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        @Sendable func files() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: directory.path)
        }
        let stub = AttemptScript([.status(200), .status(503)])
        var configured = stub.pipeline(interceptors: [ClosureRequestInterceptor { request in
            let count = try files().count
            #expect(count == 1)
            return request
        }])
        configured.temporaryDirectory = directory
        let pipeline = configured
        let endpoint = Endpoint<Int>.post("upload").body(.multipart([.text(name: "id", value: "42")]))
        #expect(try await pipeline.send(endpoint) == 7)
        #expect(try files().isEmpty)
        let failure = try #require(await #expect(throws: UlakError.self) { try await pipeline.send(endpoint) })
        #expect(failure.statusCode == 503)
        #expect(try files().isEmpty)
        let task = Task {
            try await pipeline.send(endpoint) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let cancelled = try #require(await #expect(throws: UlakError.self) { try await task.value })
        #expect(cancelled.isCancelled)
        #expect(try files().isEmpty)
        let missing = endpoint.body(.multipart([.file(name: "file", url: directory.appendingPathComponent("missing"))]))
        let encoding = try #require(await #expect(throws: UlakError.self) { try await pipeline.send(missing) })
        #expect(encoding.kind == .encoding)
        #expect(try files().isEmpty)
        #expect(stub.requests.count == 2)
    }

    @Test func progressFraction() throws {
        let base = try #require(URL(string: "https://example.test"))
        let events = OSAllocatedUnfairLock(initialState: [TransferProgress]())
        let delegate = SessionDelegate(scope: try TargetScope(baseURL: base, service: nil), pins: [], attempt: 2) {
            value in events.withLock { $0.append(value) }
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.uploadTask(with: URLRequest(url: base), from: Data())
        delegate.urlSession(session, task: task, didSendBodyData: 3, totalBytesSent: 3, totalBytesExpectedToSend: -1)
        delegate.urlSession(session, task: task, didSendBodyData: 2, totalBytesSent: 5, totalBytesExpectedToSend: 10)
        let values = events.withLock { $0 }
        #expect(values.map(\.attempt) == [2, 2])
        #expect(values.map(\.bytesTransferred) == [3, 5])
        #expect(values.map(\.totalBytes) == [nil, 10])
        #expect(values.map(\.fractionCompleted) == [nil, 0.5])
    }

    @Test func rejectsHeaderInjectionBeforeSending() async throws {
        let stub = AttemptScript([.status(200)])
        let client = try Ulak(baseURL: stub.baseURL, protocolClass: StubProtocol.self)
        for part in [
            Part.text(name: "field\r\nInjected: bad", value: "ok"),
            .data(name: "field", data: Data(), filename: "x\nX: y"),
            .data(name: "field", data: Data(), contentType: "image/jpeg\r\nInjected: bad")
        ] {
            let error = try #require(await #expect(throws: UlakError.self) {
                try await client.upload(Endpoint<Int>.post("unsafe").body(.multipart([part])))
            })
            #expect(error.kind == .encoding)
        }
        #expect(stub.requests.isEmpty)
    }
}
