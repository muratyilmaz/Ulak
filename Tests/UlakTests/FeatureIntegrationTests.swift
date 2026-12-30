import FeatureFixtures
import Foundation
import Testing
import Ulak
import UlakCore
import UlakTesting

@Suite struct FeatureIntegrationTests {
    @Test func oneClientTwoFeatures() async throws {
        let origin = StubProtocol.Scenario { request in
            switch request.value(forHTTPHeaderField: "Authorization") {
            case "Bearer original": return (401, Data())
            case "Bearer renewed": break
            default: return (403, Data())
            }
            switch request.url?.path {
            case "/legacy/profile": return (200, Data(#"{"data":{"id":7}}"#.utf8))
            case "/modern/orders": return (200, Data(#"[{"id":1},{"id":2}]"#.utf8))
            default: return (404, Data())
            }
        }
        defer { origin.remove() }
        let session = FeatureSession()
        let ready = Gate()
        let client = try Ulak(
            baseURL: origin.baseURL,
            requestInterceptors: [ClosureRequestInterceptor { request in
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer original" {
                    await ready.signal()
                    await ready.wait(for: 2)
                }
                return request
            }],
            authentication: Authentication(storage: session, refresh: { _ in await session.renew() }),
            protocolClass: StubProtocol.self
        )
        let account = AccountRepository(client: client)
        let store = OrdersRepository(client: client)
        async let profileCall = account.profile()
        async let ordersCall = store.orders()
        let (profile, orders) = try await (profileCall, ordersCall)
        #expect(profile.id == 7)
        #expect(orders.count == 2)
        let originals = origin.requests.filter { $0.value(forHTTPHeaderField: "Authorization") == "Bearer original" }
        #expect(originals.count == 2)
        let paths = Set(originals.compactMap { $0.url?.path })
        #expect(paths == Set(["/legacy/profile", "/modern/orders"]))
        #expect(await session.refreshes == 1)

        let preview = MockClient()
        await preview.stub(AccountRepository.profileEndpoint, result: .success(User(id: 8)))
        let calls = origin.requests.count
        let previewUser = try await AccountRepository(client: preview).profile()
        #expect(previewUser.id == 8)
        #expect(origin.requests.count == calls)
    }
}

private actor FeatureSession: TokenStorage {
    private var tokens: Tokens? = Tokens(access: "original", refresh: "refresh")
    private(set) var refreshes = 0

    func load() -> Tokens? { tokens }
    func save(_ tokens: Tokens?) { self.tokens = tokens }

    func renew() -> Tokens {
        refreshes += 1
        return Tokens(access: "renewed", refresh: "rotated")
    }
}
