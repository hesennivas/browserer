import Foundation

/// A syntax or structural error produced while parsing TOML.
public struct TOMLError: Error, Hashable, Sendable, CustomStringConvertible {
    public let message: String
    /// 1-based line number where the error occurred.
    public let line: Int

    public init(message: String, line: Int) {
        self.message = message
        self.line = line
    }

    public var description: String {
        "line \(line): \(message)"
    }
}

/// A parsed TOML 1.0 value.
public indirect enum TOMLValue: Sendable {
    case string(String)
    case integer(Int64)
    case float(Double)
    case bool(Bool)
    case dateTime(String)
    case array([TOMLNode])
    case table([String: TOMLNode])
}

extension TOMLValue: Equatable {
    public static func == (lhs: TOMLValue, rhs: TOMLValue) -> Bool {
        switch (lhs, rhs) {
        case let (.string(a), .string(b)): return a == b
        case let (.integer(a), .integer(b)): return a == b
        case let (.float(a), .float(b)): return (a.isNaN && b.isNaN) || a == b
        case let (.bool(a), .bool(b)): return a == b
        case let (.dateTime(a), .dateTime(b)): return a == b
        case let (.array(a), .array(b)): return a == b
        case let (.table(a), .table(b)): return a == b
        default: return false
        }
    }
}

/// A parsed TOML value paired with its 1-based source line number.
public struct TOMLNode: Equatable, Sendable {
    public let value: TOMLValue
    public let line: Int

    public init(value: TOMLValue, line: Int) {
        self.value = value
        self.line = line
    }

    public var tableValue: [String: TOMLNode]? {
        if case let .table(dict) = value { return dict }
        return nil
    }

    public var arrayValue: [TOMLNode]? {
        if case let .array(items) = value { return items }
        return nil
    }

    public var stringValue: String? {
        if case let .string(str) = value { return str }
        return nil
    }

    public var integerValue: Int64? {
        if case let .integer(n) = value { return n }
        return nil
    }

    public var floatValue: Double? {
        if case let .float(f) = value { return f }
        return nil
    }

    public var boolValue: Bool? {
        if case let .bool(b) = value { return b }
        return nil
    }
}

/// Self-contained TOML 1.0 parser producing a line-annotated value tree.
public enum TOMLParser {
    /// Parses a TOML 1.0 document and returns the root table node.
    public static func parse(_ source: String) throws -> TOMLNode {
        var parser = ParserState(source: source)
        return try parser.parseDocument()
    }
}

// MARK: - Internal Mutable Table Representation

private final class MutableTable {
    enum Kind {
        case root
        case explicitHeader
        case implicitSuper
        case dotted
        case inline
        case arrayElement
    }

    var kind: Kind
    var line: Int
    var entries: [String: Entry] = [:]

    enum Entry {
        case value(TOMLNode)
        case table(MutableTable)
        case arrayOfTables([MutableTable], line: Int)
    }

    init(kind: Kind, line: Int) {
        self.kind = kind
        self.line = line
    }

    func freeze() -> TOMLNode {
        var dict: [String: TOMLNode] = [:]
        dict.reserveCapacity(entries.count)
        for (key, entry) in entries {
            switch entry {
            case let .value(node):
                dict[key] = node
            case let .table(sub):
                dict[key] = sub.freeze()
            case let .arrayOfTables(tables, line):
                dict[key] = TOMLNode(value: .array(tables.map { $0.freeze() }), line: line)
            }
        }
        return TOMLNode(value: .table(dict), line: line)
    }
}

// MARK: - Parser State

private struct ParserState {
    private let scalars: [Unicode.Scalar]
    private var pos: Int = 0
    private var line: Int = 1

    init(source: String) {
        self.scalars = Array(source.unicodeScalars)
        // Skip optional UTF-8 BOM at the start of the document.
        if self.scalars.first == Unicode.Scalar(0xFEFF) {
            self.pos = 1
        }
    }

    private var isAtEnd: Bool { pos >= scalars.count }

    private func peek(_ offset: Int = 0) -> Unicode.Scalar? {
        let index = pos + offset
        guard index >= 0, index < scalars.count else { return nil }
        return scalars[index]
    }

    @discardableResult
    private mutating func advance() -> Unicode.Scalar? {
        guard pos < scalars.count else { return nil }
        let ch = scalars[pos]
        pos += 1
        if ch == "\n" {
            line += 1
        }
        return ch
    }

    mutating func parseDocument() throws -> TOMLNode {
        let root = MutableTable(kind: .root, line: 1)
        var currentTable = root

        while true {
            try skipWhitespaceAndCommentsAndNewlines()
            if isAtEnd { break }

            let startLine = line
            guard let ch = peek() else { break }

            if ch == "[" {
                if peek(1) == "[" {
                    currentTable = try parseArrayOfTablesHeader(root: root)
                } else {
                    currentTable = try parseTableHeader(root: root)
                }
                try expectEndOfLine()
            } else {
                let keyPath = try parseKeyPath()
                skipHorizontalWhitespace()
                guard peek() == "=" else {
                    throw TOMLError(message: "expected '=' after key", line: line)
                }
                advance()
                skipHorizontalWhitespace()
                let valueEntry = try parseValueEntry()
                try insertValue(valueEntry, at: keyPath, into: currentTable, line: startLine)
                try expectEndOfLine()
            }
        }

        return root.freeze()
    }

    // MARK: - Headers & Key Insertion

    private mutating func parseTableHeader(root: MutableTable) throws -> MutableTable {
        let headerLine = line
        advance() // '['
        skipHorizontalWhitespace()
        let keyPath = try parseKeyPath()
        skipHorizontalWhitespace()
        guard peek() == "]" else {
            throw TOMLError(message: "expected ']' to close table header", line: line)
        }
        advance()

        return try navigateTableHeader(keyPath, root: root, isArrayOfTables: false, line: headerLine)
    }

    private mutating func parseArrayOfTablesHeader(root: MutableTable) throws -> MutableTable {
        let headerLine = line
        advance() // '['
        advance() // '['
        skipHorizontalWhitespace()
        let keyPath = try parseKeyPath()
        skipHorizontalWhitespace()
        guard peek() == "]", peek(1) == "]" else {
            throw TOMLError(message: "expected ']]' to close array-of-tables header", line: line)
        }
        advance()
        advance()

        return try navigateTableHeader(keyPath, root: root, isArrayOfTables: true, line: headerLine)
    }

    private func navigateTableHeader(
        _ keyPath: [String],
        root: MutableTable,
        isArrayOfTables: Bool,
        line: Int
    ) throws -> MutableTable {
        var cursor = root
        for i in 0..<(keyPath.count - 1) {
            let key = keyPath[i]
            if let existing = cursor.entries[key] {
                switch existing {
                case let .table(sub):
                    if sub.kind == .inline {
                        throw TOMLError(message: "cannot extend inline table '\(key)'", line: line)
                    }
                    cursor = sub
                case let .arrayOfTables(tables, _):
                    guard let last = tables.last else {
                        throw TOMLError(message: "empty array of tables '\(key)'", line: line)
                    }
                    cursor = last
                case .value:
                    throw TOMLError(message: "key '\(key)' is already defined as a non-table value", line: line)
                }
            } else {
                let sub = MutableTable(kind: .implicitSuper, line: line)
                cursor.entries[key] = .table(sub)
                cursor = sub
            }
        }

        let lastKey = keyPath[keyPath.count - 1]
        if isArrayOfTables {
            let newTable = MutableTable(kind: .arrayElement, line: line)
            if let existing = cursor.entries[lastKey] {
                switch existing {
                case .arrayOfTables(var tables, let arrLine):
                    tables.append(newTable)
                    cursor.entries[lastKey] = .arrayOfTables(tables, line: arrLine)
                    return newTable
                case .table:
                    throw TOMLError(message: "cannot redefine table '\(lastKey)' as array of tables", line: line)
                case .value:
                    throw TOMLError(message: "cannot redefine value '\(lastKey)' as array of tables", line: line)
                }
            } else {
                cursor.entries[lastKey] = .arrayOfTables([newTable], line: line)
                return newTable
            }
        } else {
            if let existing = cursor.entries[lastKey] {
                switch existing {
                case let .table(sub):
                    if sub.kind == .implicitSuper {
                        sub.kind = .explicitHeader
                        sub.line = line
                        return sub
                    }
                    throw TOMLError(message: "duplicate table '[\(keyPath.joined(separator: "."))]'", line: line)
                case .arrayOfTables:
                    throw TOMLError(message: "cannot redefine array of tables '\(lastKey)' as table", line: line)
                case .value:
                    throw TOMLError(message: "key '\(lastKey)' is already defined", line: line)
                }
            } else {
                let sub = MutableTable(kind: .explicitHeader, line: line)
                cursor.entries[lastKey] = .table(sub)
                return sub
            }
        }
    }

    private func insertValue(
        _ entry: MutableTable.Entry,
        at keyPath: [String],
        into table: MutableTable,
        line: Int
    ) throws {
        var cursor = table
        for i in 0..<(keyPath.count - 1) {
            let key = keyPath[i]
            if let existing = cursor.entries[key] {
                switch existing {
                case let .table(sub):
                    if sub.kind == .inline {
                        throw TOMLError(message: "cannot add keys to inline table '\(key)'", line: line)
                    }
                    if sub.kind == .explicitHeader {
                        throw TOMLError(message: "cannot add dotted key to already-defined table '\(key)'", line: line)
                    }
                    cursor = sub
                case .arrayOfTables:
                    throw TOMLError(message: "cannot add dotted key to array of tables '\(key)'", line: line)
                case .value:
                    throw TOMLError(message: "key '\(key)' is already defined as a value", line: line)
                }
            } else {
                let sub = MutableTable(kind: .dotted, line: line)
                cursor.entries[key] = .table(sub)
                cursor = sub
            }
        }

        let lastKey = keyPath[keyPath.count - 1]
        if cursor.entries[lastKey] != nil {
            throw TOMLError(message: "duplicate key '\(lastKey)'", line: line)
        }
        cursor.entries[lastKey] = entry
    }

    // MARK: - Keys

    private mutating func parseKeyPath() throws -> [String] {
        var parts: [String] = []
        parts.append(try parseSingleKey())
        while true {
            skipHorizontalWhitespace()
            if peek() == "." {
                advance()
                skipHorizontalWhitespace()
                parts.append(try parseSingleKey())
            } else {
                break
            }
        }
        return parts
    }

    private mutating func parseSingleKey() throws -> String {
        guard let ch = peek() else {
            throw TOMLError(message: "unexpected end of input while reading key", line: line)
        }
        if ch == "\"" {
            if peek(1) == "\"", peek(2) == "\"" {
                throw TOMLError(message: "multiline strings cannot be used as keys", line: line)
            }
            return try parseBasicString()
        }
        if ch == "'" {
            if peek(1) == "'", peek(2) == "'" {
                throw TOMLError(message: "multiline strings cannot be used as keys", line: line)
            }
            return try parseLiteralString()
        }
        return try parseBareKey()
    }

    private mutating func parseBareKey() throws -> String {
        var result = String.UnicodeScalarView()
        while let ch = peek(), isBareKeyChar(ch) {
            result.append(ch)
            advance()
        }
        guard !result.isEmpty else {
            throw TOMLError(message: "expected key", line: line)
        }
        return String(result)
    }

    private func isBareKeyChar(_ ch: Unicode.Scalar) -> Bool {
        let v = ch.value
        return (v >= 0x41 && v <= 0x5A) // A-Z
            || (v >= 0x61 && v <= 0x7A) // a-z
            || (v >= 0x30 && v <= 0x39) // 0-9
            || v == 0x5F // _
            || v == 0x2D // -
    }

    // MARK: - Values

    private mutating func parseValueEntry() throws -> MutableTable.Entry {
        guard let ch = peek() else {
            throw TOMLError(message: "expected value", line: line)
        }
        if ch == "{" {
            let inlineTable = try parseInlineTable()
            return .table(inlineTable)
        }
        let node = try parseValue()
        return .value(node)
    }

    private mutating func parseValue() throws -> TOMLNode {
        let valueLine = line
        guard let ch = peek() else {
            throw TOMLError(message: "expected value", line: line)
        }

        switch ch {
        case "\"":
            if peek(1) == "\"", peek(2) == "\"" {
                let s = try parseMultilineBasicString()
                return TOMLNode(value: .string(s), line: valueLine)
            }
            let s = try parseBasicString()
            return TOMLNode(value: .string(s), line: valueLine)

        case "'":
            if peek(1) == "'", peek(2) == "'" {
                let s = try parseMultilineLiteralString()
                return TOMLNode(value: .string(s), line: valueLine)
            }
            let s = try parseLiteralString()
            return TOMLNode(value: .string(s), line: valueLine)

        case "[":
            return try parseArray()

        case "{":
            let table = try parseInlineTable()
            return table.freeze()

        default:
            return try parseScalarValue()
        }
    }

    // MARK: - Strings

    private mutating func parseBasicString() throws -> String {
        let startLine = line
        advance() // opening '"'
        var out = String.UnicodeScalarView()

        while let ch = peek() {
            if ch == "\"" {
                advance()
                return String(out)
            }
            if ch == "\n" || ch == "\r" {
                throw TOMLError(message: "unterminated basic string", line: startLine)
            }
            if ch == "\\" {
                advance()
                try parseEscapeSequence(into: &out)
                continue
            }
            try validateStringControlChar(ch)
            out.append(ch)
            advance()
        }

        throw TOMLError(message: "unterminated basic string", line: startLine)
    }

    private mutating func parseMultilineBasicString() throws -> String {
        let startLine = line
        advance(); advance(); advance() // '"""'

        // Trim a single newline immediately following the opening delimiter.
        if peek() == "\r", peek(1) == "\n" {
            advance(); advance()
        } else if peek() == "\n" {
            advance()
        }

        var out = String.UnicodeScalarView()
        while let ch = peek() {
            if ch == "\"" {
                var quoteCount = 0
                while peek(quoteCount) == "\"" {
                    quoteCount += 1
                }
                if quoteCount >= 3 {
                    if quoteCount > 5 {
                        throw TOMLError(message: "too many consecutive quotes in multiline string", line: line)
                    }
                    // Extra quotes beyond the closing 3 belong to the string content.
                    for _ in 0..<(quoteCount - 3) {
                        out.append("\"")
                    }
                    for _ in 0..<quoteCount {
                        advance()
                    }
                    return String(out)
                }
                for _ in 0..<quoteCount {
                    out.append("\"")
                    advance()
                }
                continue
            }

            if ch == "\\" {
                advance()
                // Line-ending backslash trims trailing horizontal whitespace + newline + leading whitespace/newlines.
                if isLineEndingBackslash() {
                    skipLineEndingBackslashWhitespace()
                    continue
                }
                try parseEscapeSequence(into: &out)
                continue
            }

            if ch == "\r" {
                if peek(1) == "\n" {
                    advance(); advance()
                    out.append("\n")
                    continue
                }
                throw TOMLError(message: "bare carriage return in multiline string", line: line)
            }

            if ch == "\n" {
                advance()
                out.append("\n")
                continue
            }

            try validateStringControlChar(ch)
            out.append(ch)
            advance()
        }

        throw TOMLError(message: "unterminated multiline basic string", line: startLine)
    }

    private func isLineEndingBackslash() -> Bool {
        var offset = 0
        while let ch = peek(offset) {
            if ch == " " || ch == "\t" {
                offset += 1
                continue
            }
            return ch == "\n" || (ch == "\r" && peek(offset + 1) == "\n")
        }
        return false
    }

    private mutating func skipLineEndingBackslashWhitespace() {
        while let ch = peek() {
            if ch == " " || ch == "\t" || ch == "\n" {
                advance()
            } else if ch == "\r", peek(1) == "\n" {
                advance(); advance()
            } else {
                break
            }
        }
    }

    private mutating func parseEscapeSequence(into out: inout String.UnicodeScalarView) throws {
        guard let esc = advance() else {
            throw TOMLError(message: "unexpected end of input in escape sequence", line: line)
        }
        switch esc {
        case "b": out.append(Unicode.Scalar(0x08)!)
        case "t": out.append("\t")
        case "n": out.append("\n")
        case "f": out.append(Unicode.Scalar(0x0C)!)
        case "r": out.append("\r")
        case "\"": out.append("\"")
        case "\\": out.append("\\")
        case "u":
            out.append(try parseUnicodeEscape(digits: 4))
        case "U":
            out.append(try parseUnicodeEscape(digits: 8))
        default:
            throw TOMLError(message: "invalid escape sequence '\\\(esc)'", line: line)
        }
    }

    private mutating func parseUnicodeEscape(digits: Int) throws -> Unicode.Scalar {
        var hex = ""
        hex.reserveCapacity(digits)
        for _ in 0..<digits {
            guard let ch = advance(), isHexDigit(ch) else {
                throw TOMLError(message: "expected \(digits) hex digits in unicode escape", line: line)
            }
            hex.append(Character(ch))
        }
        guard let value = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(value) else {
            throw TOMLError(message: "invalid unicode scalar '\\u\(hex)'", line: line)
        }
        return scalar
    }

    private mutating func parseLiteralString() throws -> String {
        let startLine = line
        advance() // opening '\''
        var out = String.UnicodeScalarView()

        while let ch = peek() {
            if ch == "'" {
                advance()
                return String(out)
            }
            if ch == "\n" || ch == "\r" {
                throw TOMLError(message: "unterminated literal string", line: startLine)
            }
            try validateStringControlChar(ch)
            out.append(ch)
            advance()
        }

        throw TOMLError(message: "unterminated literal string", line: startLine)
    }

    private mutating func parseMultilineLiteralString() throws -> String {
        let startLine = line
        advance(); advance(); advance() // '''

        if peek() == "\r", peek(1) == "\n" {
            advance(); advance()
        } else if peek() == "\n" {
            advance()
        }

        var out = String.UnicodeScalarView()
        while let ch = peek() {
            if ch == "'" {
                var quoteCount = 0
                while peek(quoteCount) == "'" {
                    quoteCount += 1
                }
                if quoteCount >= 3 {
                    if quoteCount > 5 {
                        throw TOMLError(message: "too many consecutive quotes in multiline literal string", line: line)
                    }
                    for _ in 0..<(quoteCount - 3) {
                        out.append("'")
                    }
                    for _ in 0..<quoteCount {
                        advance()
                    }
                    return String(out)
                }
                for _ in 0..<quoteCount {
                    out.append("'")
                    advance()
                }
                continue
            }

            if ch == "\r" {
                if peek(1) == "\n" {
                    advance(); advance()
                    out.append("\n")
                    continue
                }
                throw TOMLError(message: "bare carriage return in multiline literal string", line: line)
            }

            if ch == "\n" {
                advance()
                out.append("\n")
                continue
            }

            try validateStringControlChar(ch)
            out.append(ch)
            advance()
        }

        throw TOMLError(message: "unterminated multiline literal string", line: startLine)
    }

    private func validateStringControlChar(_ ch: Unicode.Scalar) throws {
        let v = ch.value
        if (v <= 0x08) || (v >= 0x0A && v <= 0x1F) || v == 0x7F {
            throw TOMLError(message: "unescaped control character U+\(String(v, radix: 16, uppercase: true))", line: line)
        }
    }

    // MARK: - Arrays & Inline Tables

    private mutating func parseArray() throws -> TOMLNode {
        let startLine = line
        advance() // '['
        var items: [TOMLNode] = []

        while true {
            try skipWhitespaceAndCommentsAndNewlines()
            if peek() == "]" {
                advance()
                return TOMLNode(value: .array(items), line: startLine)
            }
            if isAtEnd {
                throw TOMLError(message: "unterminated array", line: startLine)
            }

            let element = try parseValue()
            items.append(element)

            try skipWhitespaceAndCommentsAndNewlines()
            if peek() == "," {
                advance()
                continue
            }
            if peek() == "]" {
                advance()
                return TOMLNode(value: .array(items), line: startLine)
            }
            throw TOMLError(message: "expected ',' or ']' in array", line: line)
        }
    }

    private mutating func parseInlineTable() throws -> MutableTable {
        let startLine = line
        advance() // '{'
        let table = MutableTable(kind: .inline, line: startLine)

        skipHorizontalWhitespace()
        if peek() == "}" {
            advance()
            return table
        }

        while true {
            skipHorizontalWhitespace()
            if peek() == "\n" || peek() == "\r" {
                throw TOMLError(message: "newlines are not allowed in inline tables", line: line)
            }
            if isAtEnd {
                throw TOMLError(message: "unterminated inline table", line: startLine)
            }

            let entryLine = line
            let keyPath = try parseKeyPath()
            skipHorizontalWhitespace()
            guard peek() == "=" else {
                throw TOMLError(message: "expected '=' in inline table", line: line)
            }
            advance()
            skipHorizontalWhitespace()
            let valueEntry = try parseValueEntry()
            try insertValue(valueEntry, at: keyPath, into: table, line: entryLine)

            skipHorizontalWhitespace()
            if peek() == "," {
                advance()
                skipHorizontalWhitespace()
                if peek() == "}" {
                    throw TOMLError(message: "trailing comma is not allowed in inline table", line: line)
                }
                continue
            }
            if peek() == "}" {
                advance()
                return table
            }
            throw TOMLError(message: "expected ',' or '}' in inline table", line: line)
        }
    }

    // MARK: - Scalars (Booleans, Numbers, Dates)

    private mutating func parseScalarValue() throws -> TOMLNode {
        let valueLine = line
        let start = pos

        // Read until a delimiter. Note: RFC 3339 date-time allows a single space between date and time.
        while let ch = peek(), !isValueDelimiter(ch) {
            advance()
        }

        // Check if this is a date followed by a space and time (e.g. `1979-05-27 07:32:00Z`).
        if pos - start == 10, peek() == " ", let next = peek(1), isDecimalDigit(next) {
            let dateCandidate = String(String.UnicodeScalarView(scalars[start..<pos]))
            if isValidLocalDate(dateCandidate) {
                advance() // ' '
                while let ch = peek(), !isValueDelimiter(ch) {
                    advance()
                }
            }
        }

        let token = String(String.UnicodeScalarView(scalars[start..<pos]))
        guard !token.isEmpty else {
            throw TOMLError(message: "expected value", line: valueLine)
        }

        if token == "true" { return TOMLNode(value: .bool(true), line: valueLine) }
        if token == "false" { return TOMLNode(value: .bool(false), line: valueLine) }

        if token == "inf" || token == "+inf" { return TOMLNode(value: .float(.infinity), line: valueLine) }
        if token == "-inf" { return TOMLNode(value: .float(-.infinity), line: valueLine) }
        if token == "nan" || token == "+nan" || token == "-nan" {
            return TOMLNode(value: .float(.nan), line: valueLine)
        }

        if looksLikeDateOrTime(token) {
            guard isValidDateOrTime(token) else {
                throw TOMLError(message: "invalid date/time '\(token)'", line: valueLine)
            }
            return TOMLNode(value: .dateTime(token), line: valueLine)
        }

        if token.hasPrefix("0x") || token.hasPrefix("0o") || token.hasPrefix("0b") {
            let number = try parsePrefixedInteger(token, line: valueLine)
            return TOMLNode(value: .integer(number), line: valueLine)
        }

        if token.contains(".") || token.contains("e") || token.contains("E") {
            let number = try parseFloat(token, line: valueLine)
            return TOMLNode(value: .float(number), line: valueLine)
        }

        let number = try parseDecimalInteger(token, line: valueLine)
        return TOMLNode(value: .integer(number), line: valueLine)
    }

    private func isValueDelimiter(_ ch: Unicode.Scalar) -> Bool {
        ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "#" || ch == "," || ch == "]" || ch == "}"
    }

    private func parsePrefixedInteger(_ token: String, line: Int) throws -> Int64 {
        let prefix = token.prefix(2)
        let digits = String(token.dropFirst(2))
        let radix: Int
        let validDigit: (Character) -> Bool
        switch prefix {
        case "0x":
            radix = 16
            validDigit = { $0.isHexDigit }
        case "0o":
            radix = 8
            validDigit = { $0 >= "0" && $0 <= "7" }
        case "0b":
            radix = 2
            validDigit = { $0 == "0" || $0 == "1" }
        default:
            throw TOMLError(message: "invalid integer '\(token)'", line: line)
        }

        let cleaned = try stripAndValidateUnderscores(digits, validDigit: validDigit, original: token, line: line)
        guard let value = Int64(cleaned, radix: radix) else {
            throw TOMLError(message: "integer out of range '\(token)'", line: line)
        }
        return value
    }

    private func parseDecimalInteger(_ token: String, line: Int) throws -> Int64 {
        var body = token[...]
        var sign = ""
        if body.first == "+" || body.first == "-" {
            sign = String(body.removeFirst())
        }
        guard !body.isEmpty else {
            throw TOMLError(message: "invalid integer '\(token)'", line: line)
        }
        if body.first == "0" && body.count > 1 {
            throw TOMLError(message: "leading zeros are not allowed in integer '\(token)'", line: line)
        }
        let cleaned = try stripAndValidateUnderscores(String(body), validDigit: { $0 >= "0" && $0 <= "9" }, original: token, line: line)
        guard let value = Int64(sign + cleaned, radix: 10) else {
            throw TOMLError(message: "integer out of range '\(token)'", line: line)
        }
        return value
    }

    private func parseFloat(_ token: String, line: Int) throws -> Double {
        var body = token[...]
        var sign = ""
        if body.first == "+" || body.first == "-" {
            sign = String(body.removeFirst())
        }
        guard !body.isEmpty else {
            throw TOMLError(message: "invalid float '\(token)'", line: line)
        }

        // Split exponent first (case-insensitive e/E).
        let mantissa: Substring
        let exponent: Substring?
        if let expIdx = body.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            mantissa = body[..<expIdx]
            exponent = body[body.index(after: expIdx)...]
        } else {
            mantissa = body
            exponent = nil
        }

        // Split integer and fractional parts of mantissa.
        let intPart: Substring
        let fracPart: Substring?
        if let dotIdx = mantissa.firstIndex(of: ".") {
            intPart = mantissa[..<dotIdx]
            fracPart = mantissa[mantissa.index(after: dotIdx)...]
            if fracPart?.contains(".") == true {
                throw TOMLError(message: "invalid float '\(token)'", line: line)
            }
        } else {
            intPart = mantissa
            fracPart = nil
        }

        guard !intPart.isEmpty else {
            throw TOMLError(message: "invalid float '\(token)'", line: line)
        }
        if intPart.first == "0" && intPart.count > 1 {
            throw TOMLError(message: "leading zeros are not allowed in float '\(token)'", line: line)
        }

        let cleanInt = try stripAndValidateUnderscores(
            String(intPart), validDigit: { $0 >= "0" && $0 <= "9" }, original: token, line: line
        )
        var rebuilt = sign + cleanInt

        if let fracPart {
            let cleanFrac = try stripAndValidateUnderscores(
                String(fracPart), validDigit: { $0 >= "0" && $0 <= "9" }, original: token, line: line
            )
            rebuilt += "." + cleanFrac
        }

        if var expPart = exponent {
            var expSign = ""
            if expPart.first == "+" || expPart.first == "-" {
                expSign = String(expPart.removeFirst())
            }
            let cleanExp = try stripAndValidateUnderscores(
                String(expPart), validDigit: { $0 >= "0" && $0 <= "9" }, original: token, line: line
            )
            rebuilt += "e" + expSign + cleanExp
        }

        guard let value = Double(rebuilt) else {
            throw TOMLError(message: "invalid float '\(token)'", line: line)
        }
        return value
    }

    private func stripAndValidateUnderscores(
        _ text: String,
        validDigit: (Character) -> Bool,
        original: String,
        line: Int
    ) throws -> String {
        guard !text.isEmpty else {
            throw TOMLError(message: "invalid number '\(original)'", line: line)
        }
        var out = ""
        out.reserveCapacity(text.count)
        var prevWasUnderscore = false
        for (index, ch) in text.enumerated() {
            if ch == "_" {
                if index == 0 || prevWasUnderscore {
                    throw TOMLError(message: "invalid underscore placement in '\(original)'", line: line)
                }
                prevWasUnderscore = true
            } else if validDigit(ch) {
                out.append(ch)
                prevWasUnderscore = false
            } else {
                throw TOMLError(message: "invalid number '\(original)'", line: line)
            }
        }
        if prevWasUnderscore {
            throw TOMLError(message: "trailing underscore in '\(original)'", line: line)
        }
        return out
    }

    // MARK: - Date / Time Validation

    private func looksLikeDateOrTime(_ token: String) -> Bool {
        let bytes = Array(token.utf8)
        // Local/Offset Date: YYYY-MM-DD...
        if bytes.count >= 10, bytes[4] == 0x2D, bytes[7] == 0x2D,
           isASCIIDigit(bytes[0]), isASCIIDigit(bytes[1]), isASCIIDigit(bytes[2]), isASCIIDigit(bytes[3])
        {
            return true
        }
        // Local Time: HH:MM:SS...
        if bytes.count >= 8, bytes[2] == 0x3A, bytes[5] == 0x3A,
           isASCIIDigit(bytes[0]), isASCIIDigit(bytes[1])
        {
            return true
        }
        return false
    }

    private func isValidDateOrTime(_ token: String) -> Bool {
        if token.count == 10 {
            return isValidLocalDate(token)
        }
        if token.count >= 8, token[token.index(token.startIndex, offsetBy: 2)] == ":" {
            return isValidLocalTime(token)
        }
        guard token.count >= 19 else { return false }
        let idx10 = token.index(token.startIndex, offsetBy: 10)
        let datePart = String(token[..<idx10])
        let sep = token[idx10]
        guard (sep == "T" || sep == "t" || sep == " "), isValidLocalDate(datePart) else { return false }
        let rest = String(token[token.index(after: idx10)...])
        return isValidTimeWithOptionalOffset(rest)
    }

    private func isValidLocalDate(_ s: String) -> Bool {
        let b = Array(s.utf8)
        guard b.count == 10, b[4] == 0x2D, b[7] == 0x2D else { return false }
        guard let year = parseDigits(b[0..<4]),
              let month = parseDigits(b[5..<7]),
              let day = parseDigits(b[8..<10])
        else { return false }
        guard month >= 1, month <= 12, day >= 1 else { return false }
        let maxDay: Int
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: maxDay = 31
        case 4, 6, 9, 11: maxDay = 30
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            maxDay = leap ? 29 : 28
        default: return false
        }
        return day <= maxDay
    }

    private func isValidLocalTime(_ s: String) -> Bool {
        let b = Array(s.utf8)
        guard b.count >= 8, b[2] == 0x3A, b[5] == 0x3A else { return false }
        guard let hour = parseDigits(b[0..<2]),
              let minute = parseDigits(b[3..<5]),
              let second = parseDigits(b[6..<8])
        else { return false }
        guard hour <= 23, minute <= 59, second <= 60 else { return false }
        if b.count == 8 { return true }
        guard b[8] == 0x2E, b.count > 9 else { return false }
        return b[9...].allSatisfy(isASCIIDigit)
    }

    private func isValidTimeWithOptionalOffset(_ s: String) -> Bool {
        if s.hasSuffix("Z") || s.hasSuffix("z") {
            return isValidLocalTime(String(s.dropLast()))
        }
        if let signIdx = s.lastIndex(where: { $0 == "+" || $0 == "-" }) {
            let timePart = String(s[..<signIdx])
            let offsetPart = Array(s[s.index(after: signIdx)...].utf8)
            guard offsetPart.count == 5, offsetPart[2] == 0x3A,
                  let oh = parseDigits(offsetPart[0..<2]),
                  let om = parseDigits(offsetPart[3..<5]),
                  oh <= 23, om <= 59
            else { return false }
            return isValidLocalTime(timePart)
        }
        return isValidLocalTime(s)
    }

    private func parseDigits(_ slice: ArraySlice<UInt8>) -> Int? {
        var value = 0
        for byte in slice {
            guard isASCIIDigit(byte) else { return nil }
            value = value * 10 + Int(byte - 0x30)
        }
        return value
    }

    private func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= 0x30 && byte <= 0x39
    }

    private func isDecimalDigit(_ ch: Unicode.Scalar) -> Bool {
        ch.value >= 0x30 && ch.value <= 0x39
    }

    private func isHexDigit(_ ch: Unicode.Scalar) -> Bool {
        let v = ch.value
        return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x46) || (v >= 0x61 && v <= 0x66)
    }

    // MARK: - Whitespace & Comments

    private mutating func skipHorizontalWhitespace() {
        while let ch = peek(), ch == " " || ch == "\t" {
            advance()
        }
    }

    private mutating func skipComment() throws {
        guard peek() == "#" else { return }
        advance()
        while let ch = peek(), ch != "\n" && ch != "\r" {
            let v = ch.value
            if (v <= 0x08) || (v >= 0x0A && v <= 0x1F) || v == 0x7F {
                throw TOMLError(message: "invalid control character in comment", line: line)
            }
            advance()
        }
    }

    private mutating func skipWhitespaceAndCommentsAndNewlines() throws {
        while let ch = peek() {
            if ch == " " || ch == "\t" || ch == "\n" {
                advance()
            } else if ch == "\r" {
                if peek(1) == "\n" {
                    advance(); advance()
                } else {
                    throw TOMLError(message: "bare carriage return", line: line)
                }
            } else if ch == "#" {
                try skipComment()
            } else {
                break
            }
        }
    }

    private mutating func expectEndOfLine() throws {
        skipHorizontalWhitespace()
        if peek() == "#" {
            try skipComment()
        }
        if isAtEnd { return }
        if peek() == "\n" {
            advance()
            return
        }
        if peek() == "\r", peek(1) == "\n" {
            advance(); advance()
            return
        }
        throw TOMLError(message: "unexpected trailing content on line", line: line)
    }
}
