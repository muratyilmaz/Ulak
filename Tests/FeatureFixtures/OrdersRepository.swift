import Foundation
import UlakCore

public struct Order: Decodable, Sendable {
    public let id: Int
}

public struct OrdersRepository: Sendable {
    private let client: any HTTPClient

    public init(client: any HTTPClient) { self.client = client }

    public func orders() async throws(UlakError) -> [Order] {
        let modern = Service(path: "modern", defaults: .init(auth: .required))
        return try await client.send(.get("/orders").service(modern))
    }
}
