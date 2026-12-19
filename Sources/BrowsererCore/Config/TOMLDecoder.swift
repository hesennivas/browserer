import Foundation

/// Decodes `Decodable` Swift types from TOML 1.0 text or a parsed `TOMLNode`.
///
/// Unknown keys are ignored; syntax and type errors are reported as `ConfigLoadError`
/// with the dotted key path and 1-based source line number.
public struct TOMLDecoder: Sendable {
    public init() {}

    public func decode<T: Decodable>(_ type: T.Type, from source: String) throws -> T {
        let root: TOMLNode
        do {
            root = try TOMLParser.parse(source)
        } catch let error as TOMLError {
            throw ConfigLoadError(message: error.message, line: error.line)
        }
        return try decode(type, from: root)
    }

    public func decode<T: Decodable>(_ type: T.Type, from node: TOMLNode) throws -> T {
        let decoder = NodeDecoder(node: node, codingPath: [])
        do {
            return try T(from: decoder)
        } catch let error as ConfigLoadError {
            throw error
        } catch let error as DecodingError {
            throw Self.translate(error, root: node)
        } catch {
            throw ConfigLoadError(message: error.localizedDescription, line: node.line)
        }
    }

    private static func translate(_ error: DecodingError, root: TOMLNode) -> ConfigLoadError {
        switch error {
        case let .typeMismatch(_, context):
            let path = formatPath(context.codingPath)
            let line = lookupLine(at: context.codingPath, in: root)
            let detail = context.debugDescription.isEmpty ? "type mismatch" : context.debugDescription
            let message = path.isEmpty ? detail : "\(path): \(detail)"
            return ConfigLoadError(message: message, line: line)

        case let .valueNotFound(_, context):
            let path = formatPath(context.codingPath)
            let line = lookupLine(at: context.codingPath, in: root)
            let detail = context.debugDescription.isEmpty ? "missing value" : context.debugDescription
            let message = path.isEmpty ? detail : "\(path): \(detail)"
            return ConfigLoadError(message: message, line: line)

        case let .keyNotFound(key, context):
            let fullPath = context.codingPath + [key]
            let path = formatPath(fullPath)
            let line = lookupLine(at: context.codingPath, in: root)
            return ConfigLoadError(message: "\(path): missing required key", line: line)

        case let .dataCorrupted(context):
            let path = formatPath(context.codingPath)
            let line = lookupLine(at: context.codingPath, in: root)
            let detail = context.debugDescription.isEmpty ? "invalid value" : context.debugDescription
            let message = path.isEmpty ? detail : "\(path): \(detail)"
            return ConfigLoadError(message: message, line: line)

        @unknown default:
            return ConfigLoadError(message: error.localizedDescription, line: root.line)
        }
    }

    static func formatPath(_ codingPath: [any CodingKey]) -> String {
        var result = ""
        for key in codingPath {
            if let index = key.intValue {
                result += "[\(index)]"
            } else {
                if !result.isEmpty { result += "." }
                result += key.stringValue
            }
        }
        return result
    }

    static func lookupLine(at codingPath: [any CodingKey], in root: TOMLNode) -> Int {
        var current = root
        for key in codingPath {
            if let index = key.intValue {
                if case let .array(items) = current.value, index >= 0, index < items.count {
                    current = items[index]
                } else {
                    break
                }
            } else {
                if case let .table(dict) = current.value, let next = dict[key.stringValue] {
                    current = next
                } else {
                    break
                }
            }
        }
        return current.line
    }
}

// MARK: - Swift Decoder Implementation

private struct IndexCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init(intValue: Int) {
        self.intValue = intValue
        self.stringValue = "Index \(intValue)"
    }

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }
}

private struct NodeDecoder: Decoder {
    let node: TOMLNode
    let codingPath: [any CodingKey]
    let userInfo: [CodingUserInfoKey: Any] = [:]

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        guard case let .table(dict) = node.value else {
            throw ConfigLoadError(
                message: prefixPath("expected a table, found \(describeKind(node.value))"),
                line: node.line
            )
        }
        return KeyedDecodingContainer(TOMLKeyedContainer<Key>(dict: dict, line: node.line, codingPath: codingPath))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        guard case let .array(items) = node.value else {
            throw ConfigLoadError(
                message: prefixPath("expected an array, found \(describeKind(node.value))"),
                line: node.line
            )
        }
        return TOMLUnkeyedContainer(items: items, line: node.line, codingPath: codingPath)
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        TOMLSingleValueContainer(node: node, codingPath: codingPath)
    }

    private func prefixPath(_ message: String) -> String {
        let path = TOMLDecoder.formatPath(codingPath)
        return path.isEmpty ? message : "\(path): \(message)"
    }
}

private struct TOMLKeyedContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let dict: [String: TOMLNode]
    let line: Int
    let codingPath: [any CodingKey]

    var allKeys: [Key] {
        dict.keys.compactMap { Key(stringValue: $0) }
    }

    func contains(_ key: Key) -> Bool {
        dict[key.stringValue] != nil
    }

    private func requireNode(forKey key: Key) throws -> TOMLNode {
        guard let node = dict[key.stringValue] else {
            let path = TOMLDecoder.formatPath(codingPath + [key])
            throw ConfigLoadError(message: "\(path): missing required key", line: line)
        }
        return node
    }

    func decodeNil(forKey key: Key) throws -> Bool {
        dict[key.stringValue] == nil
    }

    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(Bool.self)
    }

    func decode(_ type: String.Type, forKey key: Key) throws -> String {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(String.self)
    }

    func decode(_ type: Double.Type, forKey key: Key) throws -> Double {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(Double.self)
    }

    func decode(_ type: Float.Type, forKey key: Key) throws -> Float {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(Float.self)
    }

    func decode(_ type: Int.Type, forKey key: Key) throws -> Int {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(Int.self)
    }

    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(Int8.self)
    }

    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(Int16.self)
    }

    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(Int32.self)
    }

    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(Int64.self)
    }

    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(UInt.self)
    }

    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(UInt8.self)
    }

    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(UInt16.self)
    }

    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(UInt32.self)
    }

    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 {
        let node = try requireNode(forKey: key)
        return try TOMLSingleValueContainer(node: node, codingPath: codingPath + [key]).decode(UInt64.self)
    }

    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        let node = try requireNode(forKey: key)
        let childDecoder = NodeDecoder(node: node, codingPath: codingPath + [key])
        return try T(from: childDecoder)
    }

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type,
        forKey key: Key
    ) throws -> KeyedDecodingContainer<NestedKey> {
        let node = try requireNode(forKey: key)
        return try NodeDecoder(node: node, codingPath: codingPath + [key]).container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        let node = try requireNode(forKey: key)
        return try NodeDecoder(node: node, codingPath: codingPath + [key]).unkeyedContainer()
    }

    func superDecoder() throws -> any Decoder {
        NodeDecoder(node: TOMLNode(value: .table(dict), line: line), codingPath: codingPath)
    }

    func superDecoder(forKey key: Key) throws -> any Decoder {
        let node = try requireNode(forKey: key)
        return NodeDecoder(node: node, codingPath: codingPath + [key])
    }
}

private struct TOMLUnkeyedContainer: UnkeyedDecodingContainer {
    let items: [TOMLNode]
    let line: Int
    let codingPath: [any CodingKey]
    var currentIndex: Int = 0

    var count: Int? { items.count }
    var isAtEnd: Bool { currentIndex >= items.count }

    private mutating func nextNode() throws -> (TOMLNode, [any CodingKey]) {
        guard !isAtEnd else {
            let path = TOMLDecoder.formatPath(codingPath)
            throw ConfigLoadError(message: "\(path): unexpected end of array", line: line)
        }
        let idx = currentIndex
        currentIndex += 1
        return (items[idx], codingPath + [IndexCodingKey(intValue: idx)])
    }

    mutating func decodeNil() throws -> Bool { false }

    mutating func decode(_ type: Bool.Type) throws -> Bool {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(Bool.self)
    }

    mutating func decode(_ type: String.Type) throws -> String {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(String.self)
    }

    mutating func decode(_ type: Double.Type) throws -> Double {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(Double.self)
    }

    mutating func decode(_ type: Float.Type) throws -> Float {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(Float.self)
    }

    mutating func decode(_ type: Int.Type) throws -> Int {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(Int.self)
    }

    mutating func decode(_ type: Int8.Type) throws -> Int8 {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(Int8.self)
    }

    mutating func decode(_ type: Int16.Type) throws -> Int16 {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(Int16.self)
    }

    mutating func decode(_ type: Int32.Type) throws -> Int32 {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(Int32.self)
    }

    mutating func decode(_ type: Int64.Type) throws -> Int64 {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(Int64.self)
    }

    mutating func decode(_ type: UInt.Type) throws -> UInt {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(UInt.self)
    }

    mutating func decode(_ type: UInt8.Type) throws -> UInt8 {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(UInt8.self)
    }

    mutating func decode(_ type: UInt16.Type) throws -> UInt16 {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(UInt16.self)
    }

    mutating func decode(_ type: UInt32.Type) throws -> UInt32 {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(UInt32.self)
    }

    mutating func decode(_ type: UInt64.Type) throws -> UInt64 {
        let (node, path) = try nextNode()
        return try TOMLSingleValueContainer(node: node, codingPath: path).decode(UInt64.self)
    }

    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let (node, path) = try nextNode()
        return try T(from: NodeDecoder(node: node, codingPath: path))
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type
    ) throws -> KeyedDecodingContainer<NestedKey> {
        let (node, path) = try nextNode()
        return try NodeDecoder(node: node, codingPath: path).container(keyedBy: type)
    }

    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        let (node, path) = try nextNode()
        return try NodeDecoder(node: node, codingPath: path).unkeyedContainer()
    }

    mutating func superDecoder() throws -> any Decoder {
        let (node, path) = try nextNode()
        return NodeDecoder(node: node, codingPath: path)
    }
}

private struct TOMLSingleValueContainer: SingleValueDecodingContainer {
    let node: TOMLNode
    let codingPath: [any CodingKey]

    private func typeError(expected: String) -> ConfigLoadError {
        let path = TOMLDecoder.formatPath(codingPath)
        let detail = "expected \(expected), found \(describeKind(node.value))"
        let message = path.isEmpty ? detail : "\(path): \(detail)"
        return ConfigLoadError(message: message, line: node.line)
    }

    func decodeNil() -> Bool { false }

    func decode(_ type: Bool.Type) throws -> Bool {
        guard case let .bool(v) = node.value else { throw typeError(expected: "boolean") }
        return v
    }

    func decode(_ type: String.Type) throws -> String {
        guard case let .string(v) = node.value else { throw typeError(expected: "string") }
        return v
    }

    func decode(_ type: Double.Type) throws -> Double {
        switch node.value {
        case let .float(v): return v
        case let .integer(v): return Double(v)
        default: throw typeError(expected: "float")
        }
    }

    func decode(_ type: Float.Type) throws -> Float {
        Float(try decode(Double.self))
    }

    private func decodeFixedWidth<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        guard case let .integer(v) = node.value else { throw typeError(expected: "integer") }
        guard let converted = T(exactly: v) else {
            let path = TOMLDecoder.formatPath(codingPath)
            let detail = "integer \(v) out of range for \(T.self)"
            throw ConfigLoadError(message: path.isEmpty ? detail : "\(path): \(detail)", line: node.line)
        }
        return converted
    }

    func decode(_ type: Int.Type) throws -> Int { try decodeFixedWidth(Int.self) }
    func decode(_ type: Int8.Type) throws -> Int8 { try decodeFixedWidth(Int8.self) }
    func decode(_ type: Int16.Type) throws -> Int16 { try decodeFixedWidth(Int16.self) }
    func decode(_ type: Int32.Type) throws -> Int32 { try decodeFixedWidth(Int32.self) }
    func decode(_ type: Int64.Type) throws -> Int64 { try decodeFixedWidth(Int64.self) }
    func decode(_ type: UInt.Type) throws -> UInt { try decodeFixedWidth(UInt.self) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try decodeFixedWidth(UInt8.self) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try decodeFixedWidth(UInt16.self) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try decodeFixedWidth(UInt32.self) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try decodeFixedWidth(UInt64.self) }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try T(from: NodeDecoder(node: node, codingPath: codingPath))
    }
}

private func describeKind(_ value: TOMLValue) -> String {
    switch value {
    case .string: return "string"
    case .integer: return "integer"
    case .float: return "float"
    case .bool: return "boolean"
    case .dateTime: return "date/time"
    case .array: return "array"
    case .table: return "table"
    }
}
