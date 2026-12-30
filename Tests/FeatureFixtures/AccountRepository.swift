import Foundation
import UlakCore

public struct User: Codable, Sendable {
    public let id: Int

    public init(id: Int) { self.id = id }
}

public struct AccountRepository: Sendable {
    private let client: any HTTPClient

    public init(client: any HTTPClient) { self.client = client }

    private static let legacy = Service(path: "legacy", defaults: .init(
        responseRules: ResponseRules(payload: { body in
            struct Envelope: Decodable { let data: User }
            let envelope = try JSONDecoder().decode(Envelope.self, from: body)
            return try JSONEncoder().encode(envelope.data)
        }),
        auth: .required
    ))

    public static let profileEndpoint = Endpoint<User>.get("/profile").service(legacy)

    public func profile() async throws(UlakError) -> User {
        try await client.send(Self.profileEndpoint)
    }
}
