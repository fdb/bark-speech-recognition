import Foundation

struct ReplacementRule: Identifiable, Equatable, Hashable {
    let id: UUID
    var find: String
    var replace: String

    init(id: UUID = UUID(), find: String = "", replace: String = "") {
        self.id = id
        self.find = find
        self.replace = replace
    }
}

/// Persists word and phrase replacements in a plain text file (`replacements.txt`)
/// using `find -> replace` lines so it can be edited both in Settings and in any text editor.
enum ReplacementStore {
    static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bark", isDirectory: true)
            .appendingPathComponent("replacements.txt")
    }

    static func ensureFileExists() {
        let url = fileURL
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        save([])
    }

    static func load() -> [ReplacementRule] {
        guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return parse(content)
    }

    static func save(_ rules: [ReplacementRule]) {
        let url = fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var lines = [
            "# Bark word replacements (one per line): find -> replace",
            "# Lines starting with # are ignored.",
            "",
        ]
        for rule in rules {
            let find = rule.find.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !find.isEmpty else { continue }
            let replace = rule.replace.trimmingCharacters(in: .newlines)
            lines.append("\(find) -> \(replace)")
        }
        let text = lines.joined(separator: "\n") + "\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func parse(_ content: String) -> [ReplacementRule] {
        content
            .components(separatedBy: .newlines)
            .compactMap { rawLine -> ReplacementRule? in
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
                guard let range = line.range(of: "->") else { return nil }
                let find = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let replace = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                guard !find.isEmpty else { return nil }
                return ReplacementRule(find: find, replace: replace)
            }
    }

    /// Applies the current rules from disk to `text`. Case-insensitive whole-word match when `find` starts/ends with word characters.
    static func apply(to text: String, rules: [ReplacementRule]? = nil) -> String {
        let activeRules = rules ?? load()
        guard !activeRules.isEmpty, !text.isEmpty else { return text }

        var output = text
        for rule in activeRules {
            let find = rule.find.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !find.isEmpty else { continue }
            let escaped = NSRegularExpression.escapedPattern(for: find)
            let startsWord = find.first.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false
            let endsWord = find.last.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false
            let pattern = "\(startsWord ? "\\b" : "")\(escaped)\(endsWord ? "\\b" : "")"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let template = NSRegularExpression.escapedTemplate(for: rule.replace)
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = regex.stringByReplacingMatches(in: output, options: [], range: range, withTemplate: template)
        }
        return output
    }
}
