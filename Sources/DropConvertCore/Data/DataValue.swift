import Foundation

/// Order-preserving, JSON-shaped value used as the hub for all structured-data conversions.
public indirect enum DataValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(String)               // keep original lexical form for fidelity
    case string(String)
    case array([DataValue])
    case object([(String, DataValue)])

    public static func == (a: DataValue, b: DataValue) -> Bool {
        switch (a, b) {
        case (.null, .null): true
        case let (.bool(x), .bool(y)): x == y
        case let (.number(x), .number(y)): Double(x) == Double(y)
        case let (.string(x), .string(y)): x == y
        case let (.array(x), .array(y)): x == y
        case let (.object(x), .object(y)): x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: false
        }
    }

    public subscript(key: String) -> DataValue? {
        if case .object(let pairs) = self { return pairs.first { $0.0 == key }?.1 }
        return nil
    }

    /// Plain-text rendering used for table cells.
    var cellText: String {
        switch self {
        case .null: ""
        case .bool(let b): b ? "true" : "false"
        case .number(let n): n
        case .string(let s): s
        case .array, .object: JSONCodec.encode(self, pretty: false)
        }
    }

    /// Best-effort type inference for untyped text (CSV cells, YAML plain scalars).
    static func inferred(_ s: String) -> DataValue {
        if s == "true" { return .bool(true) }
        if s == "false" { return .bool(false) }
        if JSONCodec.isNumberLiteral(s) { return .number(s) }
        return .string(s)
    }
}

// MARK: - Foundation bridging (plist)

extension DataValue {
    init(foundation any: Any) {
        switch any {
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): self = .bool(n.boolValue)
        case let n as NSNumber: self = .number(n.stringValue)
        case let s as String: self = .string(s)
        case let d as Date: self = .string(ISO8601DateFormatter().string(from: d))
        case let d as Data: self = .string(d.base64EncodedString())
        case let a as [Any]: self = .array(a.map(DataValue.init(foundation:)))
        case let d as [String: Any]:
            self = .object(d.keys.sorted().map { ($0, DataValue(foundation: d[$0]!)) })
        default: self = .null
        }
    }

    var foundationValue: Any {
        switch self {
        case .null: ""   // plist has no null
        case .bool(let b): b
        case .number(let n):
            if let i = Int(n) { i } else { Double(n) ?? 0 }
        case .string(let s): s
        case .array(let a): a.map(\.foundationValue)
        case .object(let pairs):
            Dictionary(pairs.map { ($0.0, $0.1.foundationValue) }, uniquingKeysWith: { _, new in new })
        }
    }
}
