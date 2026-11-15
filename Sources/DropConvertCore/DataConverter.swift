import Foundation
import UniformTypeIdentifiers

/// JSON / CSV / TSV / YAML / XML / PLIST conversions via the order-preserving `DataValue` hub.
public struct DataConverter: FormatConverter {
    public init() {}

    public var supportedInputs: [UTType] {
        [.json, .commaSeparatedText, .tsvText, .yamlText, .propertyList, .xml]
    }

    public func supportedOutputs(for input: UTType) -> [ConversionTarget] {
        let all: [ConversionTarget] = [.json, .jsonMinified, .csv, .tsv, .yaml, .plist]
        return all.filter { t in
            switch t {
            case .csv: !input.conforms(to: .commaSeparatedText)
            case .tsv: !input.conforms(to: .tsvText)
            case .yaml: !input.conforms(to: .yamlText)
            case .plist: !input.conforms(to: .propertyList)
            default: true
            }
        }
    }

    public func convert(inputURL: URL, target: ConversionTarget, options: ConversionOptions, progress: @escaping ProgressHandler) async throws -> URL {
        progress(0.1)
        let value = try Self.read(inputURL)
        try Task.checkCancellation()
        progress(0.6)
        let data = try Self.render(value, as: target, options: options)
        let out = OutputNaming.outputURL(for: inputURL, extension: target.fileExtension, options: options)
        do { try data.write(to: out, options: .atomic) } catch { throw ConversionError.writeFailed(error.localizedDescription) }
        progress(1)
        return out
    }

    public static func read(_ url: URL) throws -> DataValue {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw ConversionError.readFailed(error.localizedDescription) }
        let type = UTType.of(url) ?? .data
        let text = { () throws -> String in
            guard let s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                throw ConversionError.readFailed("File is not UTF-8 text")
            }
            return s
        }

        if type.conforms(to: .propertyList) || isXMLPlist(data) || data.starts(with: Array("bplist".utf8)) {
            do {
                let obj = try PropertyListSerialization.propertyList(from: data, format: nil)
                return DataValue(foundation: obj)
            } catch { throw ConversionError.readFailed(error.localizedDescription) }
        }
        if type.conforms(to: .json) { return try JSONCodec.decode(text()) }
        if type.conforms(to: .commaSeparatedText) { return DelimitedCodec.decode(try text(), delimiter: ",") }
        if type.conforms(to: .tsvText) { return DelimitedCodec.decode(try text(), delimiter: "\t") }
        if type.conforms(to: .yamlText) { return try YAMLCodec.decode(text()) }
        if type.conforms(to: .xml) { return try XMLToData.decode(data) }
        throw ConversionError.unsupportedInput(type.identifier)
    }

    static func isXMLPlist(_ data: Data) -> Bool {
        guard let head = String(data: data.prefix(512), encoding: .utf8) else { return false }
        return head.contains("<!DOCTYPE plist") || head.contains("<plist")
    }

    public static func render(_ value: DataValue, as target: ConversionTarget, options: ConversionOptions) throws -> Data {
        let string: String
        switch target {
        case .json: string = JSONCodec.encode(value, pretty: options.prettyPrint) + (options.prettyPrint ? "\n" : "")
        case .jsonMinified: string = JSONCodec.encode(value, pretty: false)
        case .csv: string = DelimitedCodec.encode(value, delimiter: ",")
        case .tsv: string = DelimitedCodec.encode(value, delimiter: "\t")
        case .yaml: string = YAMLCodec.encode(value)
        case .plist:
            let root: Any
            switch value {
            case .array, .object: root = value.foundationValue
            default: root = ["value": value.foundationValue]   // plist root must be a collection
            }
            do { return try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0) }
            catch { throw ConversionError.writeFailed(error.localizedDescription) }
        default:
            throw ConversionError.unsupportedTarget(input: "data", target: target.label)
        }
        return Data(string.utf8)
    }
}
