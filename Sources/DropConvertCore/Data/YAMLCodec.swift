import Foundation

/// Lightweight YAML support: a block-style serializer and a parser for the common subset
/// (block mappings/sequences, flow `[...]`/`{...}`, quoted & plain scalars, `|`/`>` block scalars, comments).
/// Anchors, tags and multi-document streams are not supported.
public enum YAMLCodec {
    public struct ParseError: LocalizedError {
        let message: String
        let line: Int
        public var errorDescription: String? { "Invalid YAML at line \(line): \(message)" }
    }

    // MARK: - Encoding

    public static func encode(_ v: DataValue, indent: Int = 2) -> String {
        var out = ""
        switch v {
        case .array(let a) where !a.isEmpty: writeSequence(a, level: 0, indent: indent, into: &out)
        case .object(let o) where !o.isEmpty: writeMapping(o, level: 0, indent: indent, into: &out)
        default: out = scalar(v) + "\n"
        }
        return out
    }

    private static func isBlockCollection(_ v: DataValue) -> Bool {
        switch v {
        case .array(let a): !a.isEmpty
        case .object(let o): !o.isEmpty
        default: false
        }
    }

    private static func writeMapping(_ pairs: [(String, DataValue)], level: Int, indent: Int, into out: inout String, firstLinePrefix: String? = nil) {
        let pad = String(repeating: " ", count: level * indent)
        for (i, (k, v)) in pairs.enumerated() {
            out += (i == 0 && firstLinePrefix != nil) ? firstLinePrefix! : pad
            out += key(k) + ":"
            if isBlockCollection(v) {
                out += "\n"
                if case .array(let a) = v { writeSequence(a, level: level + 1, indent: indent, into: &out) }
                if case .object(let o) = v { writeMapping(o, level: level + 1, indent: indent, into: &out) }
            } else {
                out += " " + scalar(v) + "\n"
            }
        }
    }

    private static func writeSequence(_ items: [DataValue], level: Int, indent: Int, into out: inout String) {
        let pad = String(repeating: " ", count: level * indent)
        for item in items {
            switch item {
            case .object(let o) where !o.isEmpty:
                writeMapping(o, level: level + 1, indent: indent, into: &out, firstLinePrefix: pad + "- " + String(repeating: " ", count: max(indent - 2, 0)))
            case .array(let a) where !a.isEmpty:
                out += pad + "-\n"
                writeSequence(a, level: level + 1, indent: indent, into: &out)
            default:
                out += pad + "- " + scalar(item) + "\n"
            }
        }
    }

    private static func key(_ k: String) -> String { needsQuoting(k) ? JSONCodec.quote(k) : k }

    static func scalar(_ v: DataValue) -> String {
        switch v {
        case .null: "null"
        case .bool(let b): b ? "true" : "false"
        case .number(let n): n
        case .string(let s): needsQuoting(s) ? JSONCodec.quote(s) : s
        case .array: "[]"
        case .object: "{}"
        }
    }

    static let reserved: Set<String> = ["true", "false", "null", "~", "yes", "no", "on", "off", "y", "n",
                                        "True", "False", "Null", "NULL", "TRUE", "FALSE", "Yes", "No", "YES", "NO"]

    static func needsQuoting(_ s: String) -> Bool {
        if s.isEmpty || reserved.contains(s) || JSONCodec.isNumberLiteral(s) || Double(s) != nil { return true }
        if s.first!.isWhitespace || s.last!.isWhitespace { return true }
        if "-?:,[]{}#&*!|>'\"%@`".contains(s.first!) { return true }
        if s.contains(": ") || s.contains(" #") || s.hasSuffix(":") { return true }
        return s.unicodeScalars.contains { $0.value < 0x20 || $0 == "\u{7F}" }
    }

    // MARK: - Decoding

    struct Line { let number: Int; var indent: Int; var text: String }

    public static func decode(_ text: String) throws -> DataValue {
        var lines: [Line] = []
        for (n, raw) in text.components(separatedBy: .newlines).enumerated() {
            let trimmedRight = raw.replacingOccurrences(of: "\t", with: "  ")
            let content = stripComment(trimmedRight)
            let stripped = content.trimmingCharacters(in: .whitespaces)
            if stripped == "---" || stripped == "..." || stripped.hasPrefix("%") { continue }
            let indent = content.prefix { $0 == " " }.count
            // Keep blank lines only as markers for block scalars.
            lines.append(Line(number: n + 1, indent: stripped.isEmpty ? -1 : indent, text: stripped.isEmpty ? "" : String(content.dropFirst(indent))))
        }
        var p = Parser(lines: lines)
        p.skipBlank()
        guard p.i < p.lines.count else { return .null }
        let v = try p.node(minIndent: 0)
        p.skipBlank()
        if p.i < p.lines.count { throw ParseError(message: "Unexpected content", line: p.lines[p.i].number) }
        return v
    }

    /// Removes a trailing `# comment` that is not inside quotes.
    static func stripComment(_ s: String) -> String {
        var inSingle = false, inDouble = false
        var prev: Character = " "
        for (idx, c) in zip(s.indices, s) {
            if c == "'" && !inDouble { inSingle.toggle() }
            else if c == "\"" && !inSingle && prev != "\\" { inDouble.toggle() }
            else if c == "#" && !inSingle && !inDouble && prev.isWhitespace {
                return String(s[..<idx]).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            }
            prev = c
        }
        return s
    }

    /// Finds the `key: value` separator outside quotes/brackets.
    static func splitKey(_ s: String) -> (String, String)? {
        var inSingle = false, inDouble = false, depth = 0
        let chars = Array(s)
        if let f = chars.first, "[{".contains(f) { return nil }
        for i in chars.indices {
            let c = chars[i]
            if c == "'" && !inDouble { inSingle.toggle() }
            else if c == "\"" && !inSingle && (i == 0 || chars[i - 1] != "\\") { inDouble.toggle() }
            else if !inSingle && !inDouble {
                if "[{".contains(c) { depth += 1 } else if "]}".contains(c) { depth -= 1 }
                else if c == ":" && depth == 0 && (i == chars.count - 1 || chars[i + 1] == " ") {
                    let k = String(chars[..<i]).trimmingCharacters(in: .whitespaces)
                    let v = String(chars[(i + 1)...]).trimmingCharacters(in: .whitespaces)
                    return (k, v)
                }
            }
        }
        return nil
    }

    static func isSeqItem(_ t: String) -> Bool { t == "-" || t.hasPrefix("- ") }

    struct Parser {
        var lines: [Line]
        var i = 0

        mutating func skipBlank() { while i < lines.count, lines[i].indent < 0 { i += 1 } }

        mutating func node(minIndent: Int) throws -> DataValue {
            skipBlank()
            guard i < lines.count, lines[i].indent >= minIndent else { return .null }
            let line = lines[i]
            if isSeqItem(line.text) { return try sequence(indent: line.indent) }
            if splitKey(line.text) != nil { return try mapping(indent: line.indent) }
            // A lone scalar, possibly a multi-line flow collection.
            var text = line.text
            i += 1
            if let f = text.first, "[{".contains(f) {
                while !flowBalanced(text), i < lines.count {
                    if lines[i].indent >= 0 { text += " " + lines[i].text }
                    i += 1
                }
            }
            return try YAMLCodec.scalarValue(text, line: line.number)
        }

        func flowBalanced(_ s: String) -> Bool {
            var depth = 0, inS = false, inD = false
            for c in s {
                if c == "'" && !inD { inS.toggle() } else if c == "\"" && !inS { inD.toggle() }
                else if !inS && !inD { if "[{".contains(c) { depth += 1 } else if "]}".contains(c) { depth -= 1 } }
            }
            return depth <= 0
        }

        mutating func sequence(indent: Int) throws -> DataValue {
            var items: [DataValue] = []
            while true {
                skipBlank()
                guard i < lines.count, lines[i].indent == indent, isSeqItem(lines[i].text) else { break }
                let rest = String(lines[i].text.dropFirst(1)).trimmingCharacters(in: .whitespaces)
                if rest.isEmpty {
                    i += 1
                    items.append(try node(minIndent: indent + 1))
                } else {
                    // Re-home the item's content as if it started on its own line, two columns in.
                    let offset = lines[i].text.count - rest.count
                    lines[i].indent = indent + offset
                    lines[i].text = rest
                    items.append(try node(minIndent: indent + offset))
                }
            }
            return .array(items)
        }

        mutating func mapping(indent: Int) throws -> DataValue {
            var pairs: [(String, DataValue)] = []
            while true {
                skipBlank()
                guard i < lines.count, lines[i].indent == indent, !isSeqItem(lines[i].text) else { break }
                let line = lines[i]
                guard let (rawKey, rest) = splitKey(line.text) else {
                    throw ParseError(message: "Expected 'key: value'", line: line.number)
                }
                let key: String
                if case .string(let s) = try YAMLCodec.scalarValue(rawKey, line: line.number) { key = s } else { key = rawKey }
                i += 1
                if rest.isEmpty {
                    skipBlank()
                    if i < lines.count, lines[i].indent > indent {
                        pairs.append((key, try node(minIndent: indent + 1)))
                    } else if i < lines.count, lines[i].indent == indent, isSeqItem(lines[i].text) {
                        pairs.append((key, try sequence(indent: indent)))   // "key:\n- a" (same-indent list)
                    } else {
                        pairs.append((key, .null))
                    }
                } else if let style = rest.first, "|>".contains(style), rest.count <= 3, rest.dropFirst().allSatisfy({ "+-0123456789".contains($0) }) {
                    pairs.append((key, .string(blockScalar(parentIndent: indent, folded: style == ">", chomp: rest.dropFirst().first))))
                } else {
                    var text = rest
                    if let f = text.first, "[{".contains(f) {
                        while !flowBalanced(text), i < lines.count {
                            if lines[i].indent >= 0 { text += " " + lines[i].text }
                            i += 1
                        }
                    }
                    pairs.append((key, try YAMLCodec.scalarValue(text, line: line.number)))
                }
            }
            return .object(pairs)
        }

        mutating func blockScalar(parentIndent: Int, folded: Bool, chomp: Character?) -> String {
            var collected: [String] = []
            var blockIndent: Int? = nil
            while i < lines.count {
                let l = lines[i]
                if l.indent < 0 { collected.append(""); i += 1; continue }
                if l.indent <= parentIndent { break }
                let bi = blockIndent ?? l.indent
                blockIndent = bi
                collected.append(String(repeating: " ", count: max(l.indent - bi, 0)) + l.text)
                i += 1
            }
            // Trailing blank lines belong to chomping, not content.
            while collected.last == "" { collected.removeLast() }
            var body: String
            if folded {
                body = ""
                for (n, s) in collected.enumerated() {
                    if n > 0 { body += (s.isEmpty || collected[n - 1].isEmpty) ? "\n" : " " }
                    body += s
                }
            } else {
                body = collected.joined(separator: "\n")
            }
            return chomp == "-" ? body : body + "\n"
        }
    }

    // MARK: - Scalars & flow collections

    static func scalarValue(_ text: String, line: Int) throws -> DataValue {
        let t = text.trimmingCharacters(in: .whitespaces)
        var f = FlowParser(chars: Array(t), line: line)
        let v = try f.value(topLevel: true)
        f.skipWS()
        if f.i < f.chars.count { throw ParseError(message: "Unexpected '\(String(f.chars[f.i...]))'", line: line) }
        return v
    }

    static func plain(_ s: String) -> DataValue {
        switch s {
        case "", "~", "null", "Null", "NULL": return .null
        case "true", "True", "TRUE": return .bool(true)
        case "false", "False", "FALSE": return .bool(false)
        default: break
        }
        if JSONCodec.isNumberLiteral(s) { return .number(s) }
        if let d = Double(s), !s.lowercased().contains("inf"), !s.lowercased().contains("nan"), s.first != "+" { return .number(String(d)) }
        return .string(s)
    }

    struct FlowParser {
        let chars: [Character]
        let line: Int
        var i = 0

        mutating func skipWS() { while i < chars.count, chars[i] == " " { i += 1 } }

        mutating func value(topLevel: Bool) throws -> DataValue {
            skipWS()
            guard i < chars.count else { return .null }
            switch chars[i] {
            case "[": return try seq()
            case "{": return try map()
            case "\"": return .string(try doubleQuoted())
            case "'": return .string(try singleQuoted())
            default:
                let start = i
                // In flow context, plain scalars end at , ] } ; at top level they run to end of line.
                while i < chars.count, topLevel || !",]}".contains(chars[i]) {
                    if !topLevel, chars[i] == ":", i + 1 < chars.count, chars[i + 1] == " " { break }
                    i += 1
                }
                return plain(String(chars[start..<i]).trimmingCharacters(in: .whitespaces))
            }
        }

        mutating func doubleQuoted() throws -> String {
            let start = i
            i += 1
            while i < chars.count, chars[i] != "\"" { if chars[i] == "\\" { i += 1 }; i += 1 }
            guard i < chars.count else { throw ParseError(message: "Unterminated string", line: line) }
            i += 1
            let lit = String(chars[start..<i])
            if case .string(let s)? = try? JSONCodec.decode(lit) { return s }
            return String(lit.dropFirst().dropLast())
        }

        mutating func singleQuoted() throws -> String {
            i += 1
            var s = ""
            while i < chars.count {
                if chars[i] == "'" {
                    if i + 1 < chars.count, chars[i + 1] == "'" { s.append("'"); i += 2; continue }
                    i += 1
                    return s
                }
                s.append(chars[i]); i += 1
            }
            throw ParseError(message: "Unterminated string", line: line)
        }

        mutating func seq() throws -> DataValue {
            i += 1
            var items: [DataValue] = []
            while true {
                skipWS()
                guard i < chars.count else { throw ParseError(message: "Unterminated [", line: line) }
                if chars[i] == "]" { i += 1; return .array(items) }
                items.append(try value(topLevel: false))
                skipWS()
                if i < chars.count, chars[i] == "," { i += 1 }
            }
        }

        mutating func map() throws -> DataValue {
            i += 1
            var pairs: [(String, DataValue)] = []
            while true {
                skipWS()
                guard i < chars.count else { throw ParseError(message: "Unterminated {", line: line) }
                if chars[i] == "}" { i += 1; return .object(pairs) }
                let k = try value(topLevel: false)
                skipWS()
                var v = DataValue.null
                if i < chars.count, chars[i] == ":" { i += 1; v = try value(topLevel: false) }
                pairs.append((k.cellText, v))
                skipWS()
                if i < chars.count, chars[i] == "," { i += 1 }
            }
        }
    }
}
