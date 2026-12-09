import Foundation

/// Identifiers and the on/off switch for listing conversations in iOS system search (Spotlight).
/// Items carry the hashed owner scope, so a result from another sign-in never opens here.
enum SystemSearch {
    static let enabledKey = "system.searchIndexing"
    static let maximumIndexedConversations = 300

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static func identifier(scope: String, conversation: UUID) -> String {
        scope + ":" + conversation.uuidString
    }

    /// The conversation in an indexed item, only if it belongs to the given owner scope.
    static func conversation(from identifier: String, scope: String) -> UUID? {
        guard let separator = identifier.lastIndex(of: ":"),
              identifier[..<separator] == scope else { return nil }
        return UUID(uuidString: String(identifier[identifier.index(after: separator)...]))
    }
}
