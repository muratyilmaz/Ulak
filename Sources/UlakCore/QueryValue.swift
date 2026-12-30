import Foundation

/// A literal-friendly field value for heterogeneous query and form dictionaries.
public enum QueryValue: Sendable, Encodable, ExpressibleByIntegerLiteral, ExpressibleByStringLiteral,
    ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral, ExpressibleByNilLiteral,
    ExpressibleByArrayLiteral {
    /// A string to encode as a field.
    case string(String)
    /// An integer, such as a page number.
    case int(Int)
    /// A floating-point value to encode as a number.
    case double(Double)
    /// A Boolean emitted as `true` or `false`.
    case bool(Bool)
    /// Scalar values emitted under a repeated field name.
    case array([QueryValue])
    /// An omitted query or form field.
    case null

    /// Encodes the underlying value in a single-value container.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .array(let values): try container.encode(values)
        case .null: try container.encodeNil()
        }
    }

    /// Creates an integer field from a literal.
    public init(integerLiteral value: Int) { self = .int(value) }
    /// Creates a text field from a literal.
    public init(stringLiteral value: String) { self = .string(value) }
    /// Creates a floating-point field from a literal.
    public init(floatLiteral value: Double) { self = .double(value) }
    /// Creates a Boolean field from a literal.
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    /// Marks a field for omission.
    public init(nilLiteral: ()) { self = .null }
    /// Creates a repeated field from an array literal.
    public init(arrayLiteral elements: QueryValue...) { self = .array(elements) }
}

package enum QuerySource: Sendable {
    case items([URLQueryItem])
    case model(any Encodable & Sendable)
    case custom(@Sendable () throws -> [URLQueryItem])
}
