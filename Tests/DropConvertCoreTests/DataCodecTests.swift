import Foundation
import Testing
@testable import DropConvertCore

@Suite struct JSONTests {
    @Test func roundTripPreservesKeyOrder() throws {
        let src = #"{"z":1,"a":[true,false,null],"m":{"s":"hi \"there\"\n","n":-1.5e3}}"#
        let v = try JSONCodec.decode(src)
        #expect(JSONCodec.encode(v, pretty: false) == src)
        #expect(try JSONCodec.decode(JSONCodec.encode(v, pretty: true)) == v)
    }

    @Test func unicodeEscapes() throws {
        #expect(try JSONCodec.decode(#""é😀""#) == .string("é😀"))
    }

    @Test func rejectsTrailingGarbage() {
        #expect(throws: (any Error).self) { try JSONCodec.decode("{} x") }
        #expect(throws: (any Error).self) { try JSONCodec.decode("[1,]") }
    }
}

@Suite struct CSVTests {
    @Test func rfc4180Quoting() {
        let rows = DelimitedCodec.parseRows("a,b\r\n\"x, y\",\"say \"\"hi\"\"\"\n\"multi\nline\",3\n", delimiter: ",")
        #expect(rows == [["a", "b"], ["x, y", "say \"hi\""], ["multi\nline", "3"]])
    }

    @Test func emptyTrailingField() {
        #expect(DelimitedCodec.parseRows("a,b,\n1,,\n", delimiter: ",") == [["a", "b", ""], ["1", "", ""]])
    }

    @Test func decodeInfersTypesButKeepsLeadingZeros() {
        let v = DelimitedCodec.decode("id,zip,ok\n1,02134,true\n", delimiter: ",")
        #expect(v == .array([.object([("id", .number("1")), ("zip", .string("02134")), ("ok", .bool(true))])]))
    }

    @Test func encodeArrayOfObjectsUnionsColumns() {
        let v = DataValue.array([.object([("a", .number("1"))]), .object([("b", .string("x,y"))])])
        #expect(DelimitedCodec.encode(v, delimiter: ",") == "a,b\r\n1,\r\n,\"x,y\"\r\n")
    }
}

@Suite struct YAMLTests {
    @Test func encodeDecodeRoundTrip() throws {
        let v = DataValue.object([
            ("name", .string("DropConvert")),
            ("version", .number("1.0")),
            ("tags", .array([.string("mac"), .string("yes"), .string("")])),
            ("people", .array([.object([("n", .string("a: b")), ("age", .number("3"))]), .object([("n", .string("c"))])])),
            ("nested", .object([("deep", .object([("x", .null), ("flag", .bool(false))]))])),
            ("empty", .array([])),
        ])
        let yaml = YAMLCodec.encode(v)
        #expect(try YAMLCodec.decode(yaml) == v, "\(yaml)")
    }

    @Test func parsesCommonYAML() throws {
        let src = """
        # config
        server:
          host: "localhost"   # comment
          port: 8080
          paths: [/a, '/b c', {k: v}]
        items:
        - one
        - two: 2
          three: 3
        note: |
          line 1
          line 2
        folded: >-
          a
          b
        empty:
        """
        let v = try YAMLCodec.decode(src)
        #expect(v["server"]?["host"] == .string("localhost"))
        #expect(v["server"]?["port"] == .number("8080"))
        #expect(v["server"]?["paths"] == .array([.string("/a"), .string("/b c"), .object([("k", .string("v"))])]))
        #expect(v["items"] == .array([.string("one"), .object([("two", .number("2")), ("three", .number("3"))])]))
        #expect(v["note"] == .string("line 1\nline 2\n"))
        #expect(v["folded"] == .string("a b"))
        #expect(v["empty"] == .null)
    }
}

@Suite struct ConversionTests {
    func tmpDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("dc-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test func jsonToCSVYAMLPlistAndConflictNaming() async throws {
        let dir = try tmpDir()
        let input = dir.appendingPathComponent("data.json")
        try #"[{"name":"A","n":1},{"name":"B","n":2}]"#.write(to: input, atomically: true, encoding: .utf8)
        let conv = DataConverter()
        let csv = try await conv.convert(inputURL: input, target: .csv, options: .init()) { _ in }
        #expect(try String(contentsOf: csv, encoding: .utf8) == "name,n\r\nA,1\r\nB,2\r\n")
        let csv2 = try await conv.convert(inputURL: input, target: .csv, options: .init()) { _ in }
        #expect(csv2.lastPathComponent == "data (1).csv")
        let plist = try await conv.convert(inputURL: input, target: .plist, options: .init()) { _ in }
        #expect(try DataConverter.read(plist) == .array([.object([("n", .number("1")), ("name", .string("A"))]),
                                                         .object([("n", .number("2")), ("name", .string("B"))])]))
        // JSON → JSON in the same folder must not clobber the input.
        let pretty = try await conv.convert(inputURL: input, target: .json, options: .init()) { _ in }
        #expect(pretty != input)
        #expect(try DataConverter.read(pretty) == DataConverter.read(input))
    }

    @Test func xmlToJSON() async throws {
        let dir = try tmpDir()
        let input = dir.appendingPathComponent("feed.xml")
        try #"<root id="7"><item>a</item><item>b</item><title>T</title></root>"#.write(to: input, atomically: true, encoding: .utf8)
        let v = try DataConverter.read(input)
        #expect(v == .object([("root", .object([("@id", .number("7")), ("item", .array([.string("a"), .string("b")])), ("title", .string("T"))]))]))
    }

    @Test func engineGroupsMixedDrop() throws {
        let dir = try tmpDir()
        let names = ["photo.png", "data.json", "notes.txt", "weird.xyz123"]
        for n in names { try Data("x".utf8).write(to: dir.appendingPathComponent(n)) }
        let a = ConversionEngine(ffmpegPath: nil).analyze(names.map { dir.appendingPathComponent($0) })
        #expect(a.groups.map(\.category) == [.image, .document, .data])
        #expect(a.unsupported.map(\.lastPathComponent) == ["weird.xyz123"])
        #expect(a.groups[0].targets.contains(.jpg) && !a.groups[0].targets.contains(.png) && !a.groups[0].targets.contains(.pdfMerged))
    }
}
