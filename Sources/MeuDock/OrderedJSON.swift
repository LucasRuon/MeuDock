import Foundation

// JSON that keeps the key order and the original text of strings and numbers, to edit
// ~/.claude/settings.json without reordering or rewriting what is not MeuDock's. The output follows the
// format of JSON.stringify(value, null, 2), the same one Claude Code writes: a file in that
// format comes back identical after connecting and disconnecting.

indirect enum OrderedJSON: Equatable {
    case object([(key: String, rawKey: String, value: OrderedJSON)])
    case array([OrderedJSON])
    /// `raw` is the quoted text as it was in the file (with the escapes).
    case string(value: String, raw: String)
    case number(raw: String)
    case bool(Bool)
    case null

    static func == (lhs: OrderedJSON, rhs: OrderedJSON) -> Bool {
        switch (lhs, rhs) {
        case let (.object(a), .object(b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.key == $1.key && $0.value == $1.value }
        case let (.array(a), .array(b)): return a == b
        case let (.string(a, _), .string(b, _)): return a == b
        case let (.number(a), .number(b)): return a == b
        case let (.bool(a), .bool(b)): return a == b
        case (.null, .null): return true
        default: return false
        }
    }

    // MARK: Build

    static func string(_ value: String) -> OrderedJSON { .string(value: value, raw: escape(value)) }
    static func number(_ value: Int) -> OrderedJSON { .number(raw: String(value)) }

    static func fields(_ pairs: [(String, OrderedJSON)]) -> OrderedJSON {
        .object(pairs.map { (key: $0.0, rawKey: escape($0.0), value: $0.1) })
    }

    /// Escapes like JSON.stringify: quotes, backslash and control characters.
    static func escape(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }

    // MARK: Read

    subscript(key: String) -> OrderedJSON? {
        guard case let .object(pairs) = self else { return nil }
        return pairs.first { $0.key == key }?.value
    }

    var stringValue: String? {
        if case let .string(value, _) = self { return value }
        return nil
    }

    var arrayValue: [OrderedJSON]? {
        if case let .array(items) = self { return items }
        return nil
    }

    /// Replaces (or appends at the end) the value of a key; `nil` removes the key.
    mutating func set(_ key: String, _ value: OrderedJSON?) {
        guard case var .object(pairs) = self else { return }
        if let index = pairs.firstIndex(where: { $0.key == key }) {
            if let value { pairs[index].value = value } else { pairs.remove(at: index) }
        } else if let value {
            pairs.append((key: key, rawKey: Self.escape(key), value: value))
        }
        self = .object(pairs)
    }

    // MARK: Write

    func serialized(indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent)
        let inner = String(repeating: "  ", count: indent + 1)
        switch self {
        case let .object(pairs):
            if pairs.isEmpty { return "{}" }
            let body = pairs.map { "\(inner)\"\($0.rawKey)\": \($0.value.serialized(indent: indent + 1))" }
            return "{\n" + body.joined(separator: ",\n") + "\n\(pad)}"
        case let .array(items):
            if items.isEmpty { return "[]" }
            let body = items.map { inner + $0.serialized(indent: indent + 1) }
            return "[\n" + body.joined(separator: ",\n") + "\n\(pad)]"
        case let .string(_, raw): return "\"\(raw)\""
        case let .number(raw): return raw
        case let .bool(value): return value ? "true" : "false"
        case .null: return "null"
        }
    }

    // MARK: Parse

    struct ParseError: Error {}

    static func parse(_ data: Data) throws -> OrderedJSON {
        var parser = Parser(bytes: Array(data))
        parser.skipSpace()
        let value = try parser.value(depth: 0)
        parser.skipSpace()
        guard parser.index == parser.bytes.count else { throw ParseError() }
        return value
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0

        mutating func skipSpace() {
            while index < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[index]) { index += 1 }
        }

        mutating func value(depth: Int) throws -> OrderedJSON {
            guard depth < 200, index < bytes.count else { throw ParseError() }
            switch bytes[index] {
            case UInt8(ascii: "{"): return try object(depth: depth)
            case UInt8(ascii: "["): return try array(depth: depth)
            case UInt8(ascii: "\""):
                let (value, raw) = try string()
                return .string(value: value, raw: raw)
            case UInt8(ascii: "t"): try literal("true"); return .bool(true)
            case UInt8(ascii: "f"): try literal("false"); return .bool(false)
            case UInt8(ascii: "n"): try literal("null"); return .null
            default: return try number()
            }
        }

        mutating func literal(_ word: String) throws {
            let expected = Array(word.utf8)
            guard index + expected.count <= bytes.count, Array(bytes[index..<index + expected.count]) == expected else {
                throw ParseError()
            }
            index += expected.count
        }

        mutating func number() throws -> OrderedJSON {
            let start = index
            while index < bytes.count, "+-0123456789.eE".utf8.contains(bytes[index]) { index += 1 }
            guard index > start, let raw = String(bytes: bytes[start..<index], encoding: .utf8),
                  Double(raw) != nil else { throw ParseError() }
            return .number(raw: raw)
        }

        mutating func string() throws -> (String, String) {
            index += 1
            let start = index
            while index < bytes.count, bytes[index] != UInt8(ascii: "\"") {
                if bytes[index] == UInt8(ascii: "\\") { index += 1 }
                index += 1
            }
            guard index < bytes.count, let raw = String(bytes: bytes[start..<index], encoding: .utf8) else { throw ParseError() }
            index += 1
            // The decoded value comes from JSONSerialization itself.
            guard let decoded = try? JSONSerialization.jsonObject(with: Data("\"\(raw)\"".utf8), options: .fragmentsAllowed) as? String else {
                throw ParseError()
            }
            return (decoded, raw)
        }

        mutating func object(depth: Int) throws -> OrderedJSON {
            index += 1
            var pairs: [(key: String, rawKey: String, value: OrderedJSON)] = []
            skipSpace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "}") { index += 1; return .object(pairs) }
            while true {
                skipSpace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw ParseError() }
                let (key, rawKey) = try string()
                skipSpace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw ParseError() }
                index += 1
                skipSpace()
                let value = try value(depth: depth + 1)
                pairs.append((key: key, rawKey: rawKey, value: value))
                skipSpace()
                guard index < bytes.count else { throw ParseError() }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                if bytes[index] == UInt8(ascii: "}") { index += 1; return .object(pairs) }
                throw ParseError()
            }
        }

        mutating func array(depth: Int) throws -> OrderedJSON {
            index += 1
            var items: [OrderedJSON] = []
            skipSpace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "]") { index += 1; return .array(items) }
            while true {
                skipSpace()
                items.append(try value(depth: depth + 1))
                skipSpace()
                guard index < bytes.count else { throw ParseError() }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                if bytes[index] == UInt8(ascii: "]") { index += 1; return .array(items) }
                throw ParseError()
            }
        }
    }
}
