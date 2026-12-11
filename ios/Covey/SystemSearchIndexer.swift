import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Keeps iOS system search in step with the signed-in person's conversations.
/// Only titles and the short list preview are indexed; everything is removed on sign-out,
/// when history is cleared, or when the person turns the feature off.
@MainActor
final class SystemSearchIndexer {
    static let shared = SystemSearchIndexer()
    private let index = CSSearchableIndex(name: "CoveyConversations")
    private var signature: Int?
    private var work: Task<Void, Never>?

    func update(_ rows: [ConversationSummary], owner: String?) {
        guard SystemSearch.isEnabled, let owner, CSSearchableIndex.isIndexingAvailable() else { clear(); return }
        let scope = ChatPreferences.scope(owner)
        var hasher = Hasher()
        hasher.combine(scope)
        for row in rows { hasher.combine(row.id); hasher.combine(row.revision); hasher.combine(row.title); hasher.combine(row.preview) }
        let next = hasher.finalize()
        guard next != signature else { return }
        signature = next
        let items = rows.prefix(SystemSearch.maximumIndexedConversations).map { row in
            let attributes = CSSearchableItemAttributeSet(contentType: .text)
            attributes.title = row.title.isEmpty ? L10n.text("新对话") : row.title
            if !row.preview.isEmpty { attributes.contentDescription = String(row.preview.prefix(200)) }
            attributes.contentCreationDate = row.createdAt
            attributes.contentModificationDate = row.updatedAt
            attributes.lastUsedDate = row.updatedAt
            return CSSearchableItem(uniqueIdentifier: SystemSearch.identifier(scope: scope, conversation: row.id),
                                    domainIdentifier: scope, attributeSet: attributes)
        }
        replace(with: Array(items))
    }

    func clear() {
        guard signature != 0 else { return }
        signature = 0
        replace(with: [])
    }

    /// Updates run one after another, so an older list can never land after a newer one.
    private func replace(with items: [CSSearchableItem]) {
        let previous = work
        let index = index
        work = Task {
            await previous?.value
            do {
                try await index.deleteAllSearchableItems()
                if !items.isEmpty { try await index.indexSearchableItems(items) }
            } catch {
                // System search is a convenience; the in-app history stays the source of truth.
            }
        }
    }
}
