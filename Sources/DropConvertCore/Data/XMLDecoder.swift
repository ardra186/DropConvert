import Foundation

/// Converts generic XML into a DataValue tree:
/// attributes become `@name` keys, text content `#text` (or the bare value when an element has only text),
/// repeated child elements become arrays.
enum XMLToData {
    static func decode(_ data: Data) throws -> DataValue {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), let root = delegate.root else {
            throw ConversionError.readFailed(parser.parserError?.localizedDescription ?? "Invalid XML")
        }
        return .object([(root.name, root.value)])
    }

    final class Node {
        let name: String
        var attributes: [(String, String)]
        var children: [Node] = []
        var text = ""
        init(name: String, attributes: [(String, String)]) { self.name = name; self.attributes = attributes }

        var value: DataValue {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if attributes.isEmpty && children.isEmpty { return DataValue.inferred(trimmed) }
            var pairs: [(String, DataValue)] = attributes.map { ("@" + $0.0, DataValue.inferred($0.1)) }
            var order: [String] = []
            var grouped: [String: [DataValue]] = [:]
            for c in children {
                if grouped[c.name] == nil { order.append(c.name) }
                grouped[c.name, default: []].append(c.value)
            }
            for name in order {
                let vals = grouped[name]!
                pairs.append((name, vals.count == 1 ? vals[0] : .array(vals)))
            }
            if !trimmed.isEmpty { pairs.append(("#text", .string(trimmed))) }
            return .object(pairs)
        }
    }

    final class Delegate: NSObject, XMLParserDelegate {
        var stack: [Node] = []
        var root: Node?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            stack.append(Node(name: name, attributes: attributes.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }

        func parser(_ parser: XMLParser, foundCDATA block: Data) {
            stack.last?.text += String(data: block, encoding: .utf8) ?? ""
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard let node = stack.popLast() else { return }
            if let parent = stack.last { parent.children.append(node) } else { root = node }
        }
    }
}
