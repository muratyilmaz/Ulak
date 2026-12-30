import Foundation
import Testing
@testable import Ulak
import UlakCore

@Suite struct ResponseTests {
    private struct LegacyFailure: Error, Decodable { let code: Int }
    private struct User: Decodable { let id: Int }
    private struct Page: Decodable { let page: Int }

    private static let legacy = ResponseRules(
        validate: { response in
            struct Flags: Decodable {
                struct Inner: Decodable { let success: Bool? }
                let success: Bool
                let data: Inner?
                let code: Int?
            }
            let flags = try JSONDecoder().decode(Flags.self, from: response.data)
            if !flags.success || flags.data?.success == false {
                throw LegacyFailure(code: flags.code ?? 0)
            }
        },
        payload: { data in
            struct Envelope: Decodable { let data: [String: Int] }
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            return try JSONEncoder().encode(envelope.data)
        },
        mapError: { try? JSONDecoder().decode(LegacyFailure.self, from: $0.data) }
    )

    @Test func validatesBeforeDecoding() async throws {
        let rejected = Data(#"{"success":false,"code":41}"#.utf8)
        let stub = StubProtocol.Scenario { request in
            switch request.url?.lastPathComponent {
            case "rejected": return (200, rejected)
            case "nested": return (200, Data(#"{"success":true,"data":{"success":false},"page":2,"code":42}"#.utf8))
            case "ok": return (200, Data(#"{"success":true,"data":{"id":7},"page":2}"#.utf8))
            case "unavailable": return (503, Data("unavailable".utf8))
            case "invalid": return (422, Data(#"{"code":11}"#.utf8))
            default: throw URLError(.badURL)
            }
        }
        defer { stub.remove() }
        let client = try Ulak(baseURL: stub.baseURL, protocolClass: StubProtocol.self)
        let service = Service(path: "v1", defaults: .init(responseRules: Self.legacy))
        let business = try #require(await #expect(throws: UlakError.self) {
            try await client.send(Endpoint<User>.get("rejected").service(service))
        })
        #expect(business.kind == .business)
        #expect(business.statusCode == 200)
        #expect(business.detail(as: LegacyFailure.self)?.code == 41)
        #expect(business.responseData == rejected)

        let nested = try #require(await #expect(throws: UlakError.self) {
            try await client.send(Endpoint<Page>.get("nested").service(service).fullEnvelope())
        })
        #expect(nested.kind == .business)
        #expect(nested.detail(as: LegacyFailure.self)?.code == 42)
        let wrapped = try await client.send(Endpoint<User>.get("ok").service(service))
        #expect(wrapped.id == 7)
        let full = try await client.send(Endpoint<Page>.get("ok").service(service).fullEnvelope())
        #expect(full.page == 2)

        let undecodable503 = try #require(await #expect(throws: UlakError.self) {
            try await client.send(Endpoint<User>.get("unavailable").service(service))
        })
        #expect(undecodable503.statusCode == 503)
        #expect(undecodable503.kind == .http)
        #expect(undecodable503.responseData == Data("unavailable".utf8))
        #expect(undecodable503.detail(as: LegacyFailure.self) == nil)
        let invalid = try #require(await #expect(throws: UlakError.self) {
            try await client.send(Endpoint<User>.get("invalid").service(service))
        })
        #expect(invalid.kind == .http)
        #expect(invalid.detail(as: LegacyFailure.self)?.code == 11)
    }

    @Test func rulesAndDecodersResolveIndependently() async throws {
        struct Order: Decodable { let orderNumber: Int }
        let stub = StubProtocol.Scenario { _ in
            (200, Data(#"{"success":true,"order_number":8,"data":{"order_number":9}}"#.utf8))
        }
        defer { stub.remove() }
        let defaults = RequestOptions(responseRules: .init(validate: { _ in throw LegacyFailure(code: 51) }))
        let client = try Ulak(baseURL: stub.baseURL, defaults: defaults, protocolClass: StubProtocol.self)
        let endpoint = Endpoint<Order>.get("orders")
        let inherited = try #require(await #expect(throws: UlakError.self) {
            try await client.send(endpoint)
        })
        #expect(inherited.detail(as: LegacyFailure.self)?.code == 51)
        let snakeCase: @Sendable () -> JSONDecoder = {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return decoder
        }
        let service = Service(path: "v1", defaults: .init(decoder: snakeCase, responseRules: Self.legacy))
        let plain = try await client.send(endpoint.service(service).responseRules(.init()))
        #expect(plain.orderNumber == 8)
        let wrapped = try await client.send(endpoint
            .service(Service(path: "v2", defaults: .init(responseRules: Self.legacy)))
            .decoder(snakeCase))
        #expect(wrapped.orderNumber == 9)
    }

    @Test func payloadFailurePreservesOriginalResponse() throws {
        let body = Data(#"{"success":true}"#.utf8)
        let response = HTTPResponse(status: 201, headers: [:], data: body)
        let failure = try #require(#expect(throws: UlakError.self) {
            try ResponseDecoder().decode(response, for: Endpoint<User>.get("users").responseRules(Self.legacy))
        })
        #expect(failure.kind == .decoding)
        #expect(failure.statusCode == 201)
        #expect(failure.responseData == body)
        #expect(failure.underlyingError is DecodingError)
    }

    @Test func mapsHTTPHeadersWithoutValidatingSuccess() throws {
        let response = HTTPResponse(status: 400, headers: ["Issue": "63"], data: Data())
        let rules = ResponseRules(
            validate: { _ in throw LegacyFailure(code: 99) },
            mapError: { response in
                guard let value = response.headers["Issue"], let code = Int(value) else { return nil }
                return LegacyFailure(code: code)
            }
        )
        let failure = try #require(#expect(throws: UlakError.self) {
            try ResponseDecoder().decode(response, for: Endpoint<User>.get("users").responseRules(rules))
        })
        #expect(failure.kind == .http)
        #expect(failure.detail(as: LegacyFailure.self)?.code == 63)
    }
}
