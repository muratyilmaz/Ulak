import Foundation
import os
import Testing
import Ulak
import UlakCore
import UlakLogging

@Suite struct LoggingTests {
    @Test func redactsSensitiveFields() async throws {
        let records = OSAllocatedUnfairLock(initialState: [String]())
        let events = OSAllocatedUnfairLock(initialState: [RequestEvent]())
        let stub = StubProtocol.Scenario(headers: ["Set-Cookie": "response-cookie"]) { _ in
            (503, Data("response-secret".utf8))
        }
        defer { stub.remove() }
        let client = try Ulak(
            baseURL: stub.baseURL,
            observers: [
                NetworkLogger { record in records.withLock { $0.append(record) } },
                ClosureObserver { event in events.withLock { $0.append(event) } }
            ],
            protocolClass: StubProtocol.self
        )
        let endpoint = Endpoint<Int>.post("private-path")
            .header("Authorization", "Bearer token-secret")
            .header("Cookie", "session=cookie-secret")
            .query("user", .string("user@example.test"))
            .body(.multipart([
                .data(name: "file", data: Data("file-secret".utf8), filename: "document.pdf")
            ]))
            .idempotencyKey("key-secret")
            .allowReplay(true)
            .retry(.fixed(maxRetries: 1, delay: .zero))
        let failure = await #expect(throws: UlakError.self) { try await client.send(endpoint) }
        #expect(failure?.statusCode == 503)

        let messages = records.withLock { $0 }
        let attempts = events.withLock { $0 }
        let requestID = try #require(attempts.first?.requestID)
        #expect(messages.isEmpty == false)
        #expect(messages.count == 2)
        #expect(attempts.count == 2)
        for (record, event) in zip(messages, attempts) {
            #expect(record.contains(requestID.uuidString))
            #expect(record.hasSuffix("status=503"))
            #expect(record.contains("attempt=\(event.attempt)"))
            #expect(record.contains("method=POST"))
            #expect(record.contains("durationSeconds=\(event.duration / .seconds(1))"))
            #expect(!record.contains("token-secret"))
            #expect(!record.contains("cookie-secret"))
            #expect(!record.contains("document.pdf"))
            #expect(!record.contains("user@example.test"))
            for secret in ["private-path", "file-secret", "key-secret", "response-secret", "response-cookie", ".test"] {
                #expect(!record.contains(secret))
            }
        }
    }

    @Test func failureUsesOnlyFixedCategory() async throws {
        let records = OSAllocatedUnfairLock(initialState: [String]())
        let stub = StubProtocol.Scenario { _ in
            throw URLError(.cannotFindHost, userInfo: [NSLocalizedDescriptionKey: "error-secret"])
        }
        defer { stub.remove() }
        let client = try Ulak(
            baseURL: stub.baseURL,
            observers: [NetworkLogger { record in records.withLock { $0.append(record) } }],
            protocolClass: StubProtocol.self
        )
        let endpoint = Endpoint<Int>.get("private-path").retry(.never)
        let failure = await #expect(throws: UlakError.self) { try await client.send(endpoint) }
        #expect(failure?.kind == .connectivity(.hostUnreachable))
        let messages = records.withLock { $0 }
        #expect(messages.count == 1)
        let record = try #require(messages.first)
        #expect(record.hasSuffix("error=connectivity"))
        #expect(!record.contains("error-secret"))
        #expect(!record.contains("private-path"))
        #expect(!record.contains("status="))
    }
}
