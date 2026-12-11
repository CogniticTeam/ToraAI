import Foundation

enum SidebarSearchCategory: String, CaseIterable, Identifiable, Sendable {
    case all, chats, pages, images, documents, videos
    var id: Self { self }
    var title: String {
        switch self {
        case .all: L10n.text("全部")
        case .chats: L10n.text("聊天")
        case .pages: L10n.text("页面")
        case .images: L10n.text("图像")
        case .documents: L10n.text("文档")
        case .videos: L10n.text("视频")
        }
    }
    var icon: String {
        switch self {
        case .all, .chats: "bubble.left"
        case .pages: "globe"
        case .images: "photo"
        case .documents: "doc.text"
        case .videos: "film"
        }
    }
}

enum SidebarSearchOrigin: String, Identifiable, Sendable {
    case search, recent, library
    var id: Self { self }
}

struct SidebarSearchQuery: Hashable, Sendable {
    var text = ""
    var category: SidebarSearchCategory = .all
    var origin: SidebarSearchOrigin = .search
    var pinnedOnly = false
    var oldestFirst = false
    var semantic = false

    var term: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var showsResults: Bool { !term.isEmpty || origin != .search }
    func includes(_ kind: SidebarSearchCategory) -> Bool {
        (origin != .library || kind != .chats) && (category == .all || kind == category)
    }
}

struct SidebarSearchHit: Identifiable, Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case conversation, page(URL), image(ChatImageReference), file(ChatAttachment)
    }
    let id: String
    let conversationID: UUID
    let messageID: UUID?
    let category: SidebarSearchCategory
    let title: String
    let excerpt: String
    let target: Target

    static func snippet(_ text: String, around term: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let match = term.isEmpty ? nil : line.range(of: term, options: .caseInsensitive)
        let start = match.map { line.index($0.lowerBound, offsetBy: -20, limitedBy: line.startIndex) ?? line.startIndex } ?? line.startIndex
        let end = line.index(start, offsetBy: max(140, term.count + 22), limitedBy: line.endIndex) ?? line.endIndex
        return (start == line.startIndex ? "" : "…") + String(line[start..<end]) + (end == line.endIndex ? "" : "…")
    }
}

struct SidebarSearchCursor: Hashable, Sendable {
    let updated: Double
    let conversation: String
    let item: Int
}

struct SidebarSearchPage: Sendable {
    var hits: [SidebarSearchHit] = []
    var next: SidebarSearchCursor?
}

struct SidebarMessageDestination: Identifiable, Equatable {
    let id = UUID()
    let conversation: UUID
    let message: UUID
}

extension Conversation {
    func searchHits(for query: SidebarSearchQuery) -> [SidebarSearchHit] {
        let term = query.term
        func matches(_ value: String) -> Bool { term.isEmpty || value.range(of: term, options: .caseInsensitive) != nil }
        let visible = messages.filter { $0.role == .user || $0.role == .assistant }
        var hits: [SidebarSearchHit] = []
        var seen = Set<String>()
        func append(_ key: String, _ message: UUID?, _ category: SidebarSearchCategory, _ name: String,
                    _ snippet: String, _ target: SidebarSearchHit.Target) {
            guard seen.insert(key).inserted else { return }
            hits.append(.init(id: id.uuidString + "/" + key, conversationID: id, messageID: message,
                              category: category, title: name, excerpt: SidebarSearchHit.snippet(snippet, around: term), target: target))
        }

        if query.includes(.chats) {
            let match = visible.last { !$0.text.isEmpty && matches($0.text) }
            if match != nil || matches(title) {
                append("chat", term.isEmpty ? nil : match?.id, .chats, title, match?.text ?? summary.preview, .conversation)
            }
        }
        if query.category == .chats { return hits }

        for message in visible.reversed() {
            for attachment in message.attachments ?? [] {
                let kind: SidebarSearchCategory
                switch attachment.kind {
                case .image: kind = .images
                case .video: kind = .videos
                case .file: kind = .documents
                }
                guard query.includes(kind), matches(attachment.name) || matches(title) else { continue }
                append(attachment.id.uuidString, message.id, kind, attachment.name, title,
                       kind == .images ? .image(.attachment(attachment)) : .file(attachment))
            }
            if query.includes(.images), let image = message.imageID, matches(message.text) || matches(title) {
                append("generated-" + image.uuidString, message.id, .images, title, message.text, .image(.generated(image)))
            }
            if query.includes(.pages) {
                for citation in message.citations ?? [] {
                    guard let url = citation.safeURL, matches(citation.title) || matches(citation.url) else { continue }
                    append("page-" + url.absoluteString, message.id, .pages, citation.title.isEmpty ? (url.host ?? citation.url) : citation.title,
                           citation.url, .page(url))
                }
            }
        }
        return hits
    }
}
