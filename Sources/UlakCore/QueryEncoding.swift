import Foundation

package enum QueryEncoding {
    package static func items(_ sources: [QuerySource], encoder: JSONEncoder) throws -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        for source in sources {
            switch source {
            case .items(let values): items += values
            case .model(let model): items += try fields(model, encoder: encoder)
            case .custom(let encode): items += try encode()
            }
        }
        return items
    }

    private enum FieldError: Error { case expectedObject, nestedValue(String) }

    package static func fields(_ model: any Encodable, encoder: JSONEncoder) throws -> [URLQueryItem] {
        let data = try encoder.encode(model)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FieldError.expectedObject
        }
        var items: [URLQueryItem] = []
        for (name, field) in object.sorted(by: { $0.key < $1.key }) {
            for element in field as? [Any] ?? [field] {
                let value: String
                switch element {
                case is NSNull: continue
                case let string as String: value = string
                case let number as NSNumber:
                    // JSONSerialization represents both booleans and numbers with NSNumber.
                    value = CFGetTypeID(number) == CFBooleanGetTypeID()
                        ? String(number.boolValue) : number.stringValue
                default: throw FieldError.nestedValue(name)
                }
                items.append(URLQueryItem(name: name, value: value))
            }
        }
        return items
    }
}
