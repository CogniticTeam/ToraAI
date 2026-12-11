import Foundation

/// What the person asked Covey to remember: a short profile, how they like replies, and saved facts.
/// Kept on this device for the current account and added to the system prompt only while enabled.
struct PersonalMemory: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var text: String
        var createdAt = Date()
    }

    enum RememberResult: Equatable { case saved, duplicate, full, empty }

    static let fieldLimit = 1000
    static let itemLimit = 300
    static let maximumItems = 50

    var enabled = true
    var about = ""
    var style = ""
    var items: [Item] = []

    var isEmpty: Bool {
        about.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && style.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && items.isEmpty
    }

    /// The block appended to the system prompt, or nil when off or empty.
    var prompt: String? {
        guard enabled else { return nil }
        var sections: [String] = []
        let about = Self.clean(about, limit: Self.fieldLimit)
        let style = Self.clean(style, limit: Self.fieldLimit)
        if !about.isEmpty { sections.append("<about_user>\n" + about + "\n</about_user>") }
        if !style.isEmpty { sections.append("<response_preferences>\n" + style + "\n</response_preferences>") }
        let facts = items.map { Self.clean($0.text, limit: Self.itemLimit) }.filter { !$0.isEmpty }
        if !facts.isEmpty { sections.append("<remembered_facts>\n" + facts.map { "- " + $0 }.joined(separator: "\n") + "\n</remembered_facts>") }
        return sections.isEmpty ? nil : sections.joined(separator: "\n")
    }

    mutating func remember(_ text: String) -> RememberResult {
        let value = Self.clean(text, limit: Self.itemLimit)
        guard !value.isEmpty else { return .empty }
        guard !items.contains(where: { $0.text.caseInsensitiveCompare(value) == .orderedSame }) else { return .duplicate }
        guard items.count < Self.maximumItems else { return .full }
        items.append(Item(text: value))
        return .saved
    }

    /// Trims, caps length and removes tag delimiters so saved text cannot close the prompt's sections.
    static func clean(_ text: String, limit: Int) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "<", with: "‹")
            .replacingOccurrences(of: ">", with: "›")
            .prefix(limit))
    }
}
