import Foundation

struct SearchProgress: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable { case searching, reading, complete, failed }
    var phase: Phase
    var query: String?
    var sourceCount: Int?
    var operationID: String?
    var operation: String?
    var completed: Bool?
    var resultCount: Int?
    var citations: [ChatCitation]?
    var isActive: Bool { phase == .searching || phase == .reading }
}

/// Interpret the provider's real tool events rather than estimating a percentage from elapsed time.
struct DeepSeekSearchTracker {
    private struct Operation { var kind: String; var query: String? }
    private var active: [String: Operation] = [:]
    private var sources: Set<String> = []

    mutating func consume(type: String, step: Int?, call: JSONValue?) -> SearchProgress? {
        guard case .object(let object) = call else { return nil }
        func text(_ value: JSONValue?) -> String? { if case .string(let text) = value { return text }; return nil }
        let id = text(object["id"]) ?? "step-\(step ?? 0)-\(String(describing: object["index"]))"
        let action: [String: JSONValue]
        if case .object(let value) = object["action"] { action = value } else { action = [:] }
        let rawKind = text(action["type"]) ?? text(object["kind"])
        let kind: String?
        if ["search", "image_search", "web_search"].contains(rawKind ?? "") { kind = "search" }
        else if ["open", "open_url", "browse", "read", "fetch", "find", "visit"].contains(rawKind ?? "") { kind = "browse" }
        else { kind = active[id]?.kind }
        guard let kind else { return nil }
        var query: String?
        if case .array(let values) = action["queries"] { query = values.compactMap { text($0) }.joined(separator: " · ") }
        if type == "call_started" {
            active[id] = Operation(kind: kind, query: query)
            return SearchProgress(phase: kind == "search" ? .searching : .reading, query: query, sourceCount: sources.count,
                                  operationID: id, operation: kind, completed: false)
        }
        guard type == "call_completed" else { return nil }
        let previous = active.removeValue(forKey: id)
        var references: [ChatCitation] = [], knownCount = false
        func collect(_ value: JSONValue?) {
            guard case .object(let source) = value, let url = text(source["url"]) else { return }
            let citation = ChatCitation(url: url, title: text(source["title"]) ?? "", startIndex: 0, endIndex: 0)
            guard citation.safeURL != nil, !references.contains(where: { $0.url == url }) else { return }
            references.append(citation)
        }
        if case .array(let values) = object["sources"] { knownCount = true; for value in values { collect(value) } }
        if case .object = object["page"] { knownCount = true; collect(object["page"]) }
        for reference in references { sources.insert(reference.url) }
        return SearchProgress(phase: text(object["status"]) == "failed" ? .failed : active.isEmpty ? .complete : .searching,
                              query: query ?? previous?.query, sourceCount: sources.count, operationID: id, operation: kind,
                              completed: true, resultCount: knownCount ? references.count : nil, citations: references)
    }
}
