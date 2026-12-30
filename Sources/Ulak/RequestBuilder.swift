import Foundation
import UlakCore

struct RequestBuilder: Sendable {
    let baseURL: URL
    let defaults: RequestOptions

    func build<R>(_ endpoint: Endpoint<R>) throws(UlakError) -> URLRequest {
        try build(endpoint, options: endpoint.resolvedOptions(defaults: defaults))
    }

    func build<R>(_ endpoint: Endpoint<R>, options: RequestOptions) throws(UlakError) -> URLRequest {
        var url = baseURL
        if let service = endpoint.selectedService {
            let prefix = service.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !prefix.isEmpty { url.appendPathComponent(prefix) }
        }
        let path = endpoint.path.drop(while: { $0 == "/" })
        if !path.isEmpty { url.appendPathComponent(String(path)) }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            throw UlakError(.invalidRequest)
        }

        let encoder = options.encoder?() ?? JSONEncoder()
        do {
            let items = try QueryEncoding.items(endpoint.queries, encoder: encoder)
            if !items.isEmpty { components.queryItems = (components.queryItems ?? []) + items }
        } catch {
            throw UlakError(.encoding, underlyingError: error)
        }
        guard let target = components.url else { throw UlakError(.invalidRequest) }

        var request = URLRequest(url: target)
        request.httpMethod = endpoint.method.rawValue
        if let timeout = options.timeout { request.timeoutInterval = timeout }
        do {
            switch endpoint.requestBody {
            case .json(let model):
                request.httpBody = try encoder.encode(model)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            case .form(let model):
                let values = try QueryEncoding.fields(model, encoder: encoder)
                let form = values.map { formEscape($0.name) + "=" + formEscape($0.value ?? "") }
                    .joined(separator: "&")
                request.httpBody = Data(form.utf8)
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            case .data(let data):
                request.httpBody = data
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            case .multipart, nil: break
            }
        } catch {
            throw UlakError(.encoding, underlyingError: error)
        }
        for (name, value) in options.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    private func formEscape(_ value: String) -> String {
        var result = ""
        for byte in value.utf8 {
            switch byte {
            case 65...90, 97...122, 48...57, 42, 45, 46, 95:
                result.unicodeScalars.append(UnicodeScalar(byte))
            case 32: result += "+"
            default: result += String(format: "%%%02X", byte)
            }
        }
        return result
    }
}
