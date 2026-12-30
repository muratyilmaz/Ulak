import Foundation
import os
import Testing
import Ulak
import UlakCore

@Suite struct MiddlewareTests {
    private struct IssueCode: Error { let value: Int }

    @Test func orderedHooks() async throws {
        let order = OSAllocatedUnfairLock(initialState: [String]())
        let events = OSAllocatedUnfairLock(initialState: [RequestEvent]())
        let stub = StubProtocol.Scenario { _ in (200, Data("secret-body".utf8)) }
        defer { stub.remove() }
        let client = try Ulak(
            baseURL: stub.baseURL,
            requestInterceptors: [
                ClosureRequestInterceptor { request in
                    order.withLock { $0.append("first") }
                    var request = request
                    request.setValue("one", forHTTPHeaderField: "X-First")
                    return request
                },
                ClosureRequestInterceptor { request in
                    order.withLock { $0.append("second") }
                    var request = request
                    request.setValue(request.value(forHTTPHeaderField: "X-First"), forHTTPHeaderField: "X-Second")
                    request.httpMethod = "PUT"
                    return request
                }
            ],
            responseInterceptors: [
                ClosureResponseInterceptor { response in
                    order.withLock { $0.append("transform") }
                    #expect(response.data == Data("secret-body".utf8))
                    return Data("42".utf8)
                }
            ],
            observers: [
                ClosureObserver { event in
                    order.withLock { $0.append("observer") }
                    events.withLock { $0.append(event) }
                }
            ],
            protocolClass: StubProtocol.self
        )
        let endpoint = Endpoint<Int>.post("private-path")
            .header("Authorization", "Bearer private-token")
            .query("user", .string("private-query"))
            .body(.data(Data("private-data".utf8)))
            .responseRules(.init(validate: { response in
                order.withLock { $0.append("validate") }
                #expect(response.data == Data("42".utf8))
            }))
        let result = try? await client.send(endpoint)
        #expect(order.withLock { $0 } == ["first", "second", "observer", "transform", "validate"])
        #expect(result == 42)
        #expect(stub.requests.first?.value(forHTTPHeaderField: "X-Second") == "one")
        let recorded = events.withLock { $0 }
        #expect(recorded.count == 1)
        let event = try #require(recorded.first)
        #expect(event.attempt == 1)
        #expect(event.duration >= .zero)
        #expect(event.method == .put)
        #expect(event.outcome == .status(200))
        let recordedValues = String(reflecting: event)
        for secret in ["secret-body", "private-path", "private-token", "private-query", "private-data"] {
            #expect(!recordedValues.contains(secret))
        }
    }

    @Test func revalidatesFinalTargetBeforeSending() async throws {
        let original = StubProtocol.Scenario { _ in (204, Data()) }
        let newHost = StubProtocol.Scenario { _ in (204, Data()) }
        defer { original.remove(); newHost.remove() }
        let client = try Ulak(
            baseURL: original.baseURL,
            requestInterceptors: [ClosureRequestInterceptor { request in
                var request = request
                request.url = newHost.baseURL
                return request
            }],
            protocolClass: StubProtocol.self
        )
        let failure = await #expect(throws: UlakError.self) {
            try await client.send(Endpoint<EmptyResponse>.get("users"))
        }
        #expect(failure?.kind == .security)
        #expect(newHost.requests.count == 0)
        #expect(original.requests.isEmpty)
    }

    @Test func preservesRawStatusAndMapsHeadersAfterTransformations() async throws {
        let events = OSAllocatedUnfairLock(initialState: [RequestEvent]())
        let stub = StubProtocol.Scenario(headers: ["Issue": "63"]) { _ in (401, Data("raw".utf8)) }
        defer { stub.remove() }
        let client = try Ulak(
            baseURL: stub.baseURL,
            responseInterceptors: [
                ClosureResponseInterceptor { response in
                    #expect(response.status == 401)
                    return response.data + Data("-first".utf8)
                },
                ClosureResponseInterceptor { response in
                    #expect(response.status == 401)
                    return response.data + Data("-second".utf8)
                }
            ],
            observers: [ClosureObserver { event in events.withLock { $0.append(event) } }],
            protocolClass: StubProtocol.self
        )
        let endpoint = Endpoint<Int>.get("users").responseRules(.init(mapError: { response in
            guard let value = response.headers["Issue"], let code = Int(value) else { return nil }
            return IssueCode(value: code)
        }))
        let failure = try #require(await #expect(throws: UlakError.self) { try await client.send(endpoint) })
        #expect(events.withLock { $0.first?.outcome } == .status(401))
        #expect(failure.statusCode == 401)
        #expect(failure.kind == .http)
        #expect(failure.responseData == Data("raw-first-second".utf8))
        #expect(failure.detail(as: IssueCode.self)?.value == 63)
    }

    @Test func reportsTransportFailuresOncePerAttempt() async throws {
        let events = OSAllocatedUnfairLock(initialState: [RequestEvent]())
        let stub = StubProtocol.Scenario { _ in throw URLError(.cannotFindHost) }
        defer { stub.remove() }
        let client = try Ulak(
            baseURL: stub.baseURL,
            observers: [ClosureObserver { event in events.withLock { $0.append(event) } }],
            protocolClass: StubProtocol.self
        )
        for _ in 0..<2 {
            _ = await #expect(throws: UlakError.self) { try await client.send(Endpoint<Int>.get("users")) }
        }
        let recorded = events.withLock { $0 }
        #expect(recorded.map(\.outcome) == Array(repeating: .failure(.connectivity(.hostUnreachable)), count: 2))
        #expect(Set(recorded.map(\.requestID)).count == 2)
    }

    @Test func preservesTypedHookFailures() async throws {
        let stub = StubProtocol.Scenario { _ in (201, Data("5".utf8)) }
        defer { stub.remove() }
        let client = try Ulak(
            baseURL: stub.baseURL,
            requestInterceptors: [ClosureRequestInterceptor { request in
                if request.url?.lastPathComponent == "reject" { throw IssueCode(value: 17) }
                return request
            }],
            responseInterceptors: [ClosureResponseInterceptor { _ in throw IssueCode(value: 21) }],
            protocolClass: StubProtocol.self
        )
        let request = await #expect(throws: UlakError.self) { try await client.send(Endpoint<Int>.get("reject")) }
        #expect(request?.detail(as: IssueCode.self)?.value == 17)
        #expect(stub.requests.isEmpty)
        let response = await #expect(throws: UlakError.self) { try await client.send(Endpoint<Int>.get("ok")) }
        #expect(response?.detail(as: IssueCode.self)?.value == 21)
        #expect(response?.statusCode == 201)
        #expect(response?.responseData == Data("5".utf8))
    }
}
