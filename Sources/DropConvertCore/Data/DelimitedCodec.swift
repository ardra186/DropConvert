import Foundation

/// RFC 4180 CSV (and TSV) parser/writer.
public enum DelimitedCodec {
    public static func parseRows(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var fieldStarted = false
        var it = Array(text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)[...]

        func endField() { row.append(field); field = ""; fieldStarted = false }
        func endRow() { endField(); rows.append(row); row = [] }

        while let c = it.popFirst() {
            if inQuotes {
                if c == "\"" {
                    if it.first == "\"" { field.append("\""); it.removeFirst() } else { inQuotes = false }
                } else {
                    field.append(c)
                }
                continue
            }
            switch c {
            case "\"" where !fieldStarted && field.isEmpty:
                inQuotes = true; fieldStarted = true
            case delimiter:
                endField()
            case "\r\n", "\n", "\r":   // Swift treats CRLF as a single Character
                endRow()
            default:
                field.append(c); fieldStarted = true
            }
        }
        if fieldStarted || !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }

    /// First row is treated as headers → array of objects.
    public static func decode(_ text: String, delimiter: Character) -> DataValue {
        let rows = parseRows(text, delimiter: delimiter)
        guard let header = rows.first else { return .array([]) }
        let keys = uniqueHeaders(header)
        return .array(rows.dropFirst().map { cells in
            .object(keys.enumerated().map { i, k in (k, i < cells.count ? DataValue.inferred(cells[i]) : .string("")) })
        })
    }

    static func uniqueHeaders(_ header: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return header.enumerated().map { i, raw in
            let base = raw.isEmpty ? "column\(i + 1)" : raw
            let n = seen[base, default: 0]
            seen[base] = n + 1
            return n == 0 ? base : "\(base)_\(n + 1)"
        }
    }

    public static func encode(_ value: DataValue, delimiter: Character) -> String {
        let table = tabulate(value)
        return table.map { $0.map { escape($0, delimiter: delimiter) }.joined(separator: String(delimiter)) }
            .joined(separator: "\r\n") + "\r\n"
    }

    /// Flattens any value into header + rows.
    static func tabulate(_ value: DataValue) -> [[String]] {
        switch value {
        case .array(let items) where items.allSatisfy({ if case .object = $0 { true } else { false } }) && !items.isEmpty:
            var columns: [String] = []
            var seen = Set<String>()
            for case .object(let pairs) in items {
                for (k, _) in pairs where !seen.contains(k) { seen.insert(k); columns.append(k) }
            }
            return [columns] + items.map { item in columns.map { item[$0]?.cellText ?? "" } }
        case .array(let items):
            return items.map { item in
                if case .array(let cells) = item { return cells.map(\.cellText) }
                return [item.cellText]
            }
        case .object(let pairs):
            // A single record. If it wraps one array of records (e.g. {"items": [...]}), unwrap it.
            if pairs.count == 1, case .array = pairs[0].1 { return tabulate(pairs[0].1) }
            return [pairs.map(\.0), pairs.map { $0.1.cellText }]
        default:
            return [[value.cellText]]
        }
    }

    static func escape(_ s: String, delimiter: Character) -> String {
        if delimiter == "\t" {
            // TSV: no quoting convention; replace control chars instead.
            return s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
        }
        if s.contains(delimiter) || s.contains("\"") || s.contains("\n") || s.contains("\r") || s.hasPrefix(" ") || s.hasSuffix(" ") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }
}
