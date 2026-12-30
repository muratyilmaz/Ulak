import Foundation
import UlakCore

struct ResponseDecoder {
    private let resolvedOptions: RequestOptions?

    init(resolvedOptions: RequestOptions? = nil) {
        self.resolvedOptions = resolvedOptions
    }

    func decode<R>(_ response: HTTPResponse, for endpoint: Endpoint<R>) throws(UlakError) -> R {
        let options = resolvedOptions ?? endpoint.resolvedOptions(defaults: .init())
        let rules = options.responseRules ?? ResponseRules()

        func failure(_ kind: UlakError.Kind, _ cause: (any Error)?) -> UlakError {
            UlakError(kind, statusCode: response.status, responseData: response.data, underlyingError: cause)
        }

        guard (200..<300).contains(response.status) else {
            throw failure(.http, rules.mapError(response))
        }
        do {
            try rules.validate(response)
        } catch {
            throw failure(error is DecodingError ? .decoding : .business, error)
        }

        if response.status == 204 || response.data.isEmpty {
            guard R.self == EmptyResponse.self, let empty = EmptyResponse() as? R else {
                let error = DecodingError.valueNotFound(
                    R.self,
                    .init(codingPath: [], debugDescription: "Empty body requires EmptyResponse")
                )
                throw failure(.decoding, error)
            }
            return empty
        }

        do {
            let data = endpoint.usesFullEnvelope ? response.data : try rules.payload(response.data)
            return try (options.decoder?() ?? JSONDecoder()).decode(R.self, from: data)
        } catch {
            throw failure(.decoding, error)
        }
    }
}
