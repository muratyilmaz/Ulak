import Foundation
import Testing
@testable import Ulak
import UlakCore

@Suite struct RequestTests {
    private typealias Call = Endpoint<EmptyResponse>
    private let builder = RequestBuilder(
        baseURL: URL(string: "https://example.test/api")!,
        defaults: .init(headers: ["Accept-Language": "en", "X-App": "client"], timeout: 45)
    )
    private enum Orders: EndpointGroup {
        static let service = Service(
            path: "/v1/",
            defaults: .init(headers: ["ACCEPT-LANGUAGE": "fr"], timeout: 30)
        )
    }

    @Test func caseCollisionsWithinOneHeaderBatchUseLexicalOrder() throws {
        let builder = RequestBuilder(baseURL: URL(string: "https://example.test")!, defaults: .init())
        for index in 0..<16 {
            let upper = "X-FIELD-\(index)"
            let lower = upper.lowercased()
            let endpoint = Endpoint<Int>.get("check").headers([upper: "upper", lower: "lower"])
            #expect(try builder.build(endpoint).value(forHTTPHeaderField: upper) == "lower")
            #expect(try builder.build(endpoint.header(upper, "last")).value(forHTTPHeaderField: lower) == "last")
        }
    }

    @Test func mergesAndEncodes() throws {
        for path in ["orders", "/orders"] {
            let endpoint = Call.get(path).service(Orders.service)
                .header("accept-language", "de")
                .headers(["Accept-Language": "tr"])
                .timeout(15)
                .query(["tag": ["a & b", "ç"], "missing": nil, "active": true, "limit": 20, "q": "a+b"])
            let request = try builder.build(endpoint)
            let url = try #require(request.url)
            #expect(url.path == "/api/v1/orders")
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(items.filter { $0.name == "tag" }.compactMap(\.value) == ["a & b", "ç"])
            #expect(!items.map(\.name).contains("missing"))
            #expect(items.contains(URLQueryItem(name: "active", value: "true")))
            #expect(items.contains(URLQueryItem(name: "limit", value: "20")))
            #expect(items.contains(URLQueryItem(name: "q", value: "a+b")))
            let headers = request.allHTTPHeaderFields ?? [:]
            #expect(headers.filter { $0.key.lowercased() == "accept-language" }.map(\.value) == ["tr"])
            #expect(request.value(forHTTPHeaderField: "X-App") == "client")
            #expect(request.timeoutInterval == 15)
        }
        let inherited = try builder.build(Call.get("orders").service(Orders.service))
        #expect(inherited.timeoutInterval == 30)
        #expect(inherited.value(forHTTPHeaderField: "Accept-Language") == "fr")
        let original = try builder.build(Call.get("orders"))
        #expect(original.timeoutInterval == 45)
        #expect(original.value(forHTTPHeaderField: "Accept-Language") == "en")
    }

    @Test func encodesForm() throws {
        let request = try builder.build(Call.post("orders").body(.form(["q": "a b&c"])))
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(request.httpBody == Data("q=a+b%26c".utf8))
    }

    @Test func encodesJSON() throws {
        struct Order: Encodable { let id: Int }
        let request = try builder.build(Call.put("orders").body(.json(Order(id: 7))))
        #expect(request.httpMethod == "PUT")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.httpBody == Data(#"{"id":7}"#.utf8))
    }

    @Test func preservesRawBody() throws {
        let request = try builder.build(Call.patch("orders")
            .body(.data(Data([0, 255]))).header("Content-Type", "image/png"))
        #expect(request.httpMethod == "PATCH")
        #expect(request.httpBody == Data([0, 255]))
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "image/png")
    }
}

extension RequestTests {
    @Test func combinesQuerySources() throws {
        struct Filter: Encodable {
            let tags: [String?]
            let active: Bool
            let missing: Int?
        }
        let page = 2
        let flag = false
        let name = "a+b"
        let endpoint: Call = Orders.endpoint(.head, "orders")
            .query(["page": page, "limit": 20])
            .query("page", .int(page + 1))
            .query(["flag": .bool(flag), "name": .string(name), "price": 1.5])
            .query(Filter(tags: ["first", nil, "last"], active: true, missing: nil))
            .query([URLQueryItem(name: "tag", value: "end")])
        let request = try builder.build(endpoint)
        #expect(request.httpMethod == "HEAD")
        let url = try #require(request.url)
        #expect(url.path == "/api/v1/orders")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.filter { $0.name == "page" }.compactMap(\.value) == ["2", "3"])
        #expect(items.filter { $0.name == "tags" }.compactMap(\.value) == ["first", "last"])
        #expect(items.contains(URLQueryItem(name: "name", value: "a+b")))
        #expect(items.contains(URLQueryItem(name: "flag", value: "false")))
        #expect(items.contains(URLQueryItem(name: "price", value: "1.5")))
        #expect(items.contains(URLQueryItem(name: "active", value: "true")))
        #expect(!items.map(\.name).contains("missing"))
        #expect(items.last == URLQueryItem(name: "tag", value: "end"))
    }

    @Test func nestedQueryNeedsExplicitEncoder() throws {
        struct Nested: Encodable { let filter: [String: Int] }
        let model = Nested(filter: ["id": 7])
        let endpoint = Call.options("orders")
        let failure = try #require(#expect(throws: UlakError.self) {
            try builder.build(endpoint.query(model))
        })
        #expect(failure.kind == .encoding)
        #expect(failure.underlyingError != nil)
        let request = try builder.build(endpoint.query(model) { value in
            value.filter.map { URLQueryItem(name: $0.key, value: String($0.value)) }
        })
        #expect(request.url?.query == "id=7")
        #expect(request.httpMethod == "OPTIONS")
    }

    @Test func formModelEscapesUTF8AndDelimiters() throws {
        struct Search: Encodable { let q: [String] }
        let request = try builder.build(Call.delete("orders").body(.form(Search(q: ["ç +", "%="]))))
        #expect(request.httpMethod == "DELETE")
        #expect(request.httpBody == Data("q=%C3%A7+%2B&q=%25%3D".utf8))
    }

    @Test func requestCodecsAreResolvedPerCall() async throws {
        struct Order: Codable { let orderID: Int }
        let model = Order(orderID: 7)
        let service = Service(path: "v1", defaults: .init(encoder: {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            return encoder
        }))
        let endpoint = Call.post("orders").service(service).body(.json(model))
        #expect(try builder.build(endpoint).httpBody == Data(#"{"order_id":7}"#.utf8))
        #expect(try builder.build(endpoint.encoder { JSONEncoder() }).httpBody == Data(#"{"orderID":7}"#.utf8))

        struct Reply: Decodable { let orderNumber: Int }
        let scenario = StubProtocol.Scenario { _ in (200, Data(#"{"order_number":7}"#.utf8)) }
        defer { scenario.remove() }
        let client = try Ulak(baseURL: scenario.baseURL, protocolClass: StubProtocol.self)
        let read = Endpoint<Reply>.get("orders").service(service).decoder {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return decoder
        }
        let reply = try await client.send(read)
        #expect(reply.orderNumber == 7)
        #expect(scenario.requests.first?.url?.path == "/v1/orders")
    }
}
