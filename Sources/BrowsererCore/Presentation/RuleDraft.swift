import Foundation

/// Checks the `host` condition of a rule: an exact host (`github.com`) or a wildcard
/// (`*.github.com`, which also matches `github.com`).
public enum HostPattern {
    public enum Problem: Error, Hashable, Sendable, CustomStringConvertible {
        case hasScheme
        case hasPath
        case hasPort
        case misplacedWildcard
        case emptyLabel
        case invalidCharacter(Character)
        case hyphenAtLabelEdge

        public var description: String {
            switch self {
            case .hasScheme: "Enter only the host, without http:// or https://"
            case .hasPath: "Enter only the host; use Path prefix for the path"
            case .hasPort: "Ports are not supported in host patterns"
            case .misplacedWildcard: "A wildcard is only allowed as a leading *. (e.g. *.example.com)"
            case .emptyLabel: "The host has an empty part (two dots in a row, or a leading or trailing dot)"
            case let .invalidCharacter(char): "\"\(char)\" is not allowed in a host"
            case .hyphenAtLabelEdge: "A part of the host cannot start or end with a hyphen"
            }
        }
    }

    /// The canonical form of `pattern` (trimmed, lowercased), or the first problem found.
    /// An empty pattern is valid and means "any host".
    public static func validate(_ pattern: String) -> Result<String, Problem> {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return .success("") }
        if trimmed.contains("://") { return .failure(.hasScheme) }
        if trimmed.contains("/") { return .failure(.hasPath) }
        if trimmed.contains(":") { return .failure(.hasPort) }

        var body = Substring(trimmed)
        if body.hasPrefix("*.") {
            body = body.dropFirst(2)
        }
        if body.contains("*") { return .failure(.misplacedWildcard) }

        let labels = body.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            guard !label.isEmpty else { return .failure(.emptyLabel) }
            if let bad = label.first(where: { !($0.isLetter || $0.isNumber || $0 == "-") }) {
                return .failure(.invalidCharacter(bad))
            }
            if label.hasPrefix("-") || label.hasSuffix("-") { return .failure(.hyphenAtLabelEdge) }
        }
        return .success(trimmed)
    }
}

/// A rule being edited in Settings: free-form text fields that become a `RoutingRule` once valid.
public struct RuleDraft: Hashable, Sendable {
    public enum Issue: Hashable, Sendable, CustomStringConvertible {
        case missingName
        case missingTarget
        case noConditions
        case host(HostPattern.Problem)
        case pathPrefix

        public var description: String {
            switch self {
            case .missingName: "Give the rule a name"
            case .missingTarget: "Choose where matching links open"
            case .noConditions: "Set at least one of source app, host or path prefix"
            case let .host(problem): problem.description
            case .pathPrefix: "A path prefix starts with /"
            }
        }
    }

    public var name: String
    public var sourceApp: String
    public var host: String
    public var pathPrefix: String
    public var target: TargetID?

    public init(name: String = "", sourceApp: String = "", host: String = "", pathPrefix: String = "", target: TargetID? = nil) {
        self.name = name
        self.sourceApp = sourceApp
        self.host = host
        self.pathPrefix = pathPrefix
        self.target = target
    }

    public init(_ rule: RoutingRule) {
        self.init(
            name: rule.name,
            sourceApp: rule.sourceApp ?? "",
            host: rule.host ?? "",
            pathPrefix: rule.pathPrefix ?? "",
            target: rule.target
        )
    }

    public var hostProblem: HostPattern.Problem? {
        if case let .failure(problem) = HostPattern.validate(host) { return problem }
        return nil
    }

    public var issues: [Issue] {
        var issues: [Issue] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append(.missingName) }
        if target == nil { issues.append(.missingTarget) }
        if let hostProblem { issues.append(.host(hostProblem)) }
        let path = Self.trimmed(pathPrefix)
        if let path, !path.hasPrefix("/") { issues.append(.pathPrefix) }
        if Self.trimmed(sourceApp) == nil, Self.trimmed(host) == nil, path == nil { issues.append(.noConditions) }
        return issues
    }

    /// The rule, with empty fields left unset, or nil while there are issues.
    public var rule: RoutingRule? {
        guard issues.isEmpty, let target, case let .success(host) = HostPattern.validate(host) else { return nil }
        return RoutingRule(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceApp: Self.trimmed(sourceApp),
            host: host.isEmpty ? nil : host,
            pathPrefix: Self.trimmed(pathPrefix),
            target: target
        )
    }

    private static func trimmed(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

public extension RoutingRule {
    /// One-line summary of the conditions, e.g. `from com.tinyspeck.slackmacgap, *.github.com/org`.
    var conditionSummary: String {
        var parts: [String] = []
        if let host {
            parts.append(host + (pathPrefix ?? ""))
        } else if let pathPrefix {
            parts.append("path \(pathPrefix)")
        }
        if let sourceApp {
            parts.append("from \(sourceApp)")
        }
        return parts.isEmpty ? "Any link" : parts.joined(separator: ", ")
    }
}

public enum RuleListEditing {
    /// A name for a copy of `name` that no rule in `existing` has: `X copy`, `X copy 2`, ...
    public static func copyName(for name: String, existing: [RoutingRule]) -> String {
        let names = Set(existing.map(\.name))
        let base = "\(name) copy"
        guard names.contains(base) else { return base }
        var counter = 2
        while names.contains("\(base) \(counter)") { counter += 1 }
        return "\(base) \(counter)"
    }
}
