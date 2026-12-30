import Foundation
import Testing
import Ulak
import UlakCore

private struct User: Decodable, Sendable {
    let id: Int
}

@Suite struct UlakTests {
    @Test func typedRoundTrip() async throws {
        let stub = StubProtocol.Scenario { request in
            switch (request.httpMethod, request.url?.path, request.url?.query) {
            case ("GET", "/api/v1/users/7", "search=a%20%26%20b"):
                return (200, Data(#"{"id":7}"#.utf8))
            case ("GET", "/api/v1/missing", nil):
                return (404, Data("missing user".utf8))
            case ("GET", "/api/v1/malformed", nil):
                return (200, Data("invalid".utf8))
            case ("DELETE", "/api/v1/users/7", nil):
                return (204, Data())
            default:
                throw URLError(.badURL)
            }
        }
        defer { stub.remove() }
        let client: any HTTPClient = try Ulak(
            baseURL: stub.baseURL.appendingPathComponent("api/v1"),
            protocolClass: StubProtocol.self
        )
        let missing = try #require(await #expect(throws: UlakError.self) {
            try await client.send(Endpoint<User>(.get, "missing"))
        })
        #expect(missing.statusCode == 404)
        #expect(missing.responseData == Data("missing user".utf8))

        for path in ["users/7", "/users/7"] {
            let endpoint = Endpoint<User>(.get, path).query([
                URLQueryItem(name: "search", value: "a & b")
            ])
            let user = try await client.send(endpoint)
            #expect(user.id == 7)
        }
        let resolvedPaths = stub.requests.dropFirst().compactMap { $0.url?.path }
        #expect(resolvedPaths == ["/api/v1/users/7", "/api/v1/users/7"])

        let malformed = try #require(await #expect(throws: UlakError.self) {
            try await client.send(Endpoint<User>(.get, "malformed"))
        })
        #expect(malformed.isDecodingFailure)
        #expect(malformed.underlyingError is DecodingError)

        let deleteResult = try await client.send(Endpoint<EmptyResponse>(.delete, "users/7"))
        #expect(deleteResult == EmptyResponse())
    }

    @Test func noContentRequiresEmptyResponse() async throws {
        let stub = StubProtocol.Scenario { _ in (204, Data()) }
        defer { stub.remove() }
        let client = try Ulak(baseURL: stub.baseURL, protocolClass: StubProtocol.self)
        let failure = try #require(await #expect(throws: UlakError.self) {
            try await client.send(Endpoint<User>(.delete, "users/7"))
        })
        #expect(failure.isDecodingFailure)
        #expect(failure.statusCode == 204)

        let optionalFailure = try #require(await #expect(throws: UlakError.self) {
            try await client.send(Endpoint<EmptyResponse?>(.delete, "users/7"))
        })
        #expect(optionalFailure.isDecodingFailure)
        #expect(optionalFailure.statusCode == 204)
    }
}
