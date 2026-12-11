import Foundation

struct MarkdownTable: Equatable, Sendable {
    let headers: [String]
    let rows: [[String]]
    static func parse(_ text: String) -> Self? {
        let lines = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 2 else { return nil }
        let headers = cells(lines[0]), separators = cells(lines[1])
        guard headers.count >= 2, headers.count <= 24, separators.count == headers.count,
              separators.allSatisfy({ $0.range(of: "^:?-{3,}:?$", options: .regularExpression) != nil }) else { return nil }
        return Self(headers: headers, rows: lines.dropFirst(2).map { line in
            let value = cells(line)
            return Array((value + Array(repeating: "", count: headers.count)).prefix(headers.count))
        })
    }
    var plainText: String { ([headers] + rows).map { $0.joined(separator: "\t") }.joined(separator: "\n") }
    private static func cells(_ line: String) -> [String] {
        var line = line.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("|") { line.removeFirst() }
        if line.hasSuffix("|") && !line.hasSuffix("\\|") { line.removeLast() }
        var result: [String] = [], cell = "", escaping = false, code = false
        for character in line {
            if escaping { cell.append(character); escaping = false; continue }
            if character == "\\" { escaping = true; continue }
            if character == "`" { code.toggle() }
            if character == "|" && !code { result.append(cell.trimmingCharacters(in: .whitespaces)); cell = "" }
            else { cell.append(character) }
        }
        if escaping { cell.append("\\") }
        result.append(cell.trimmingCharacters(in: .whitespaces)); return result
    }
}
