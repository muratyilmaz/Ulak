import Foundation
import Testing
@testable import Ulak
import UlakCore

// Exercise the same sessions, delegates and URLSession APIs as Pipeline.load.
// Only the test requests use the HTTP loopback origin. Redirects still require HTTPS.
@Suite(.disabled(if: try CacheFixture.loopbackRestricted(), "Sandbox denies loopback bind"),
       .timeLimit(.minutes(1)))
struct FoundationIntegrationTests {
    private func scope(for origin: CacheFixture) throws -> TargetScope {
        var components = URLComponents(url: origin.baseURL, resolvingAgainstBaseURL: false)!
        components.scheme = "https"
        return try TargetScope(baseURL: components.url!, service: nil)
    }

    @Test func rejectsCleartextRedirect() async throws {
        let origin = try CacheFixture()
        let sessions = Sessions(protocolClass: nil)
        let delegate = SessionDelegate(scope: try scope(for: origin), pins: [])
        let request = URLRequest(url: origin.baseURL.appendingPathComponent("redirect"), timeoutInterval: 5)
        let (_, response) = try await sessions.session(for: .failFast).data(for: request, delegate: delegate)
        #expect((response as? HTTPURLResponse)?.statusCode == 302)
        #expect(delegate.securityFailure?.kind == .security)
        #expect(origin.hits("denied") == 0)
    }

    @Test(arguments: ["upload", "download"])
    func cancelsAfterPartialTransfer(_ direction: String) async throws {
        let origin = try CacheFixture()
        let sessions = Sessions(protocolClass: nil)
        let session = sessions.session(for: .waitForConnection)
        #expect(session.configuration.waitsForConnectivity)
        let events = AsyncStream<TransferProgress>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let delegate = SessionDelegate(scope: try scope(for: origin), pins: []) { update in
            if update.bytesTransferred > 0 { events.continuation.yield(update) }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(direction)
        let url = origin.baseURL.appendingPathComponent(direction)
        let task = Task { () -> UlakError? in
            defer { events.continuation.finish() }
            var request = URLRequest(url: url, timeoutInterval: 5)
            do {
                if direction == "upload" {
                    request.httpMethod = "POST"
                    try Data(repeating: 65, count: 16 * 1024 * 1024).write(to: file)
                    _ = try await session.upload(for: request, fromFile: file, delegate: delegate)
                } else {
                    let writer = try DownloadWriter(destination: file)
                    defer { writer.cleanUp() }
                    _ = try await delegate.receive(request, from: session, into: writer)
                }
            } catch let error as UlakError {
                return error
            } catch {
                return delegate.failure(for: error)
            }
            return nil
        }
        var progress = events.stream.makeAsyncIterator()
        let event = await progress.next()
        let deadline = ContinuousClock.now + .seconds(2)
        while origin.hits(direction) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        let error = await task.value
        #expect(error?.isCancelled == true)
        #expect(origin.hits(direction) == 1)
        let update = try #require(event)
        #expect(update.bytesTransferred > 0)
        let total = try #require(update.totalBytes)
        #expect(update.bytesTransferred < total)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(files == (direction == "upload" ? ["upload"] : []))
    }
}
