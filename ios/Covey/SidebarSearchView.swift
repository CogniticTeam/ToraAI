import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct SidebarSearchView: View {
    let close: () -> Void
    let openedConversation: () -> Void
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @FocusState private var focused: Bool
    @State private var query: SidebarSearchQuery
    @State private var hits: [SidebarSearchHit] = []
    @State private var next: SidebarSearchCursor?
    @State private var loading = false
    @State private var loadFailed = false
    @State private var retry = 0
    @State private var completedRequest: Request?
    @State private var selectionTask: Task<Void, Never>?
    @State private var openingID: String?
    @State private var image: ChatImageReference?
    @State private var file: SearchPreviewFile?

    init(origin: SidebarSearchOrigin, close: @escaping () -> Void, openedConversation: @escaping () -> Void) {
        self.close = close
        self.openedConversation = openedConversation
        _query = State(initialValue: SidebarSearchQuery(category: origin == .recent ? .chats : .all, origin: origin))
    }

    private struct Request: Hashable {
        let owner: String
        let search: SidebarSearchQuery
        let retry: Int
    }
    private var request: Request { .init(owner: model.owner, search: query, retry: retry) }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 680
            VStack(spacing: 0) {
                if query.showsResults {
                    filters.padding(.top, wide ? 16 : 8)
                    results
                } else {
                    VStack(spacing: 24) {
                        Image(systemName: "magnifyingglass").font(.system(size: 26, weight: .medium))
                            .foregroundStyle(CoveyColor.authSecondary).frame(height: 28)
                        Text(L10n.text("搜索聊天、文件和网页")).font(.body)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("search-prompt")
                }
                dock
                    .padding(.horizontal, wide ? 24 : 12)
                    .padding(.top, 6)
                    .padding(.bottom, focused ? 8 : 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .foregroundStyle(.primary)
        .tint(.primary)
        .task {
            if query.origin != .library, model.semanticHistory, model.appleCapabilities.semanticSearch {
                query.category = .chats
                query.semantic = true
            }
            if query.origin == .search {
                await Task.yield()
                if !Task.isCancelled { focused = true }
            }
        }
        .task(id: request) { await load(request) }
        .onChange(of: request) { _, _ in selectionTask?.cancel(); openingID = nil }
        .onDisappear { selectionTask?.cancel() }
        .onChange(of: model.owner) { _, _ in image = nil; file = nil; close() }
        .onChange(of: model.canUseAccount) { _, allowed in if !allowed { image = nil; file = nil; close() } }
        .fullScreenCover(item: $image) { reference in
            ChatImageViewer(initial: reference, gallery: hits.compactMap { hit in
                if case let .image(item) = hit.target { return item }
                return nil
            })
            .workspaceSidebar()
            .environmentObject(model)
        }
        .quickLookPreview(Binding(get: { file?.url }, set: { if $0 == nil { file = nil } }))
        .coveyFeedback()
        .accessibilityAction(.escape) { leave() }
    }

    private var filters: some View {
        HStack(spacing: 12) {
            Menu {
                Picker(L10n.text("排列顺序"), selection: $query.oldestFirst) {
                    Text(L10n.text("最近优先")).tag(false)
                    Text(L10n.text("最早优先")).tag(true)
                }
                .disabled(query.semantic)
                Toggle(L10n.text("仅置顶"), isOn: $query.pinnedOnly)
                if model.appleCapabilities.semanticSearch && query.origin != .library {
                    Toggle(L10n.text("智能检索"), isOn: Binding(get: { query.semantic }, set: { enabled in
                        model.semanticHistory = enabled
                        query.semantic = enabled
                        if enabled { query.category = .chats }
                    }))
                }
            } label: {
                SidebarFilterGlyph().stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    .frame(width: 19, height: 19)
                    .foregroundStyle(query.pinnedOnly || query.oldestFirst || query.semantic ? CoveyColor.controlInk : CoveyColor.inputHint)
                    .frame(width: 52, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("筛选")).accessibilityIdentifier("search-filters")
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(SidebarSearchCategory.allCases.filter { query.origin != .library || $0 != .chats }) { category in
                        Button {
                            query.category = category
                            if category != .chats { query.semantic = false }
                        } label: {
                            Text(category.title)
                                .font(.system(size: 17, weight: query.category == category ? .medium : .regular))
                                .foregroundStyle(query.category == category ? CoveyColor.controlInk : CoveyColor.inputHint)
                                .padding(.horizontal, 16)
                                .frame(minHeight: 44)
                                .background(query.category == category ? Color.primary.opacity(0.046) : .clear, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(query.category == category ? .isSelected : [])
                        .accessibilityIdentifier("search-tab-" + category.rawValue)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("search-categories")
        }
        .padding(.leading, 16)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var results: some View {
        if hits.isEmpty {
            VStack(spacing: 12) {
                if loading { ProgressView() }
                else if loadFailed {
                    Button(L10n.text("重试")) { retry += 1 }
                } else {
                    Image(systemName: "magnifyingglass").font(.system(size: 25)).foregroundStyle(.secondary)
                    Text(query.term.isEmpty ? L10n.text("暂无内容") : L10n.text("没有找到匹配的内容"))
                        .font(.body).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("search-empty-results")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(hits) { hit in
                            Button { select(hit) } label: {
                                HStack(spacing: 16) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.105), lineWidth: 1)
                                        if openingID == hit.id { ProgressView().controlSize(.small) }
                                        else if hit.category == .chats {
                                            SidebarBubbleGlyph().stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                                                .frame(width: 20, height: 20)
                                        } else { Image(systemName: hit.category.icon).font(.system(size: 20, weight: .medium)) }
                                    }
                                    .frame(width: 40, height: 40)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(marked(hit.title, secondary: false)).font(.system(size: 17)).lineLimit(1)
                                        if !hit.excerpt.isEmpty {
                                            Text(marked(hit.excerpt, secondary: true)).font(.system(size: 13)).lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 16)
                                .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("search-hit-" + hit.id)
                            .contextMenu {
                                Button(L10n.text("查看所在对话"), systemImage: "bubble.left") { select(hit, original: true) }
                            }
                            .id(hit.id)
                        }
                        if let next, !loadFailed {
                            ProgressView().frame(maxWidth: .infinity, minHeight: 44)
                                .task(id: next) { await load(request, after: next) }
                        } else if loadFailed {
                            Button(L10n.text("重试")) { retry += 1 }.frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                    .padding(.top, 10)
                }
                .contentMargins(.bottom, 8, for: .scrollContent)
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("sidebar-search-results")
                .onChange(of: request) { _, _ in if let first = hits.first { proxy.scrollTo(first.id, anchor: .top) } }
            }
        }
    }

    private var dock: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 12) {
                HStack(spacing: 0) {
                    Image(systemName: "magnifyingglass").font(.system(size: 19, weight: .medium))
                        .frame(width: 46, height: 44).accessibilityHidden(true)
                    TextField(L10n.text("搜索"), text: $query.text)
                        .font(.body)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .submitLabel(.search).focused($focused)
                        .tint(Color(uiColor: .systemBlue))
                        .onSubmit { focused = false }
                        .accessibilityLabel(L10n.text("搜索对话内容"))
                        .accessibilityIdentifier("history-search-field")
                    if !query.text.isEmpty {
                        Button { query.text = ""; focused = true } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 21))
                                .foregroundStyle(CoveyColor.authSecondary)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(L10n.text("清除搜索"))
                        .accessibilityIdentifier("search-clear")
                    }
                }
                .padding(.leading, 1).padding(.trailing, 8)
                .frame(height: 48)
                .glassEffect(.regular, in: Capsule())
                Button(action: leave) {
                    Image(systemName: "xmark").font(.system(size: 23, weight: .medium))
                        .frame(width: 48, height: 48)
                        .glassEffect(.regular.interactive(), in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction)
                .accessibilityLabel(L10n.text("关闭搜索")).accessibilityIdentifier("search-close")
            }
        }
    }

    private func marked(_ text: String, secondary: Bool) -> AttributedString {
        var value = AttributedString(text)
        value.foregroundColor = secondary ? CoveyColor.authSecondary : CoveyColor.controlInk
        let term = query.term
        guard !term.isEmpty else { return value }
        var start = text.startIndex
        while start < text.endIndex, let range = text.range(of: term, options: .caseInsensitive, range: start..<text.endIndex),
              !range.isEmpty, let lower = AttributedString.Index(range.lowerBound, within: value),
              let upper = AttributedString.Index(range.upperBound, within: value) {
            value[lower..<upper].font = .system(size: secondary ? 13 : 17, weight: .semibold)
            value[lower..<upper].foregroundColor = CoveyColor.controlInk
            start = range.upperBound
        }
        return value
    }

    @MainActor private func load(_ current: Request, after cursor: SidebarSearchCursor? = nil) async {
        if cursor == nil, completedRequest == current { return }
        if cursor == nil { completedRequest = nil }
        if cursor == nil { hits = []; next = nil; loading = current.search.showsResults }
        loadFailed = false
        guard current.search.showsResults else { return }
        do {
            if cursor == nil && !current.search.term.isEmpty { try await Task.sleep(for: .milliseconds(170)) }
            let page = try await model.searchSidebar(current.search, after: cursor)
            try Task.checkCancellation()
            guard current == request else { return }
            if cursor == nil { hits = page.hits }
            else {
                let existing = Set(hits.map(\.id))
                hits.append(contentsOf: page.hits.filter { !existing.contains($0.id) })
            }
            next = page.next
            completedRequest = current
            loading = false
        } catch is CancellationError {
            return
        } catch {
            guard current == request && !Task.isCancelled else { return }
            loadFailed = true
            loading = false
            model.show(error)
        }
    }

    private func select(_ hit: SidebarSearchHit, original: Bool = false) {
        selectionTask?.cancel()
        focused = false
        openingID = original || hit.target == .conversation ? nil : hit.id
        let scope = model.owner
        selectionTask = Task { @MainActor in
            defer { if openingID == hit.id { openingID = nil } }
            guard !Task.isCancelled, model.owner == scope, model.canUseAccount else { return }
            do {
                if original || hit.target == .conversation {
                    if await model.openSearchResult(hit), !Task.isCancelled { openedConversation() }
                    return
                }
                switch hit.target {
                case .conversation: break
                case .page(let url): openURL(url)
                case .image(let reference): image = reference
                case .file(let attachment):
                    let bytes = try await model.attachmentData(attachment)
                    try Task.checkCancellation()
                    guard model.owner == scope, model.canUseAccount else { return }
                    file = try SearchPreviewFile(attachment, bytes: bytes)
                }
            } catch is CancellationError {} catch { if scope == model.owner { model.show(error) } }
        }
    }

    private func leave() {
        selectionTask?.cancel()
        focused = false
        close()
    }
}

struct SidebarFilterGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (y, x) in [(5.0, 12.0), (15.0, 7.0)] {
            path.move(to: CGPoint(x: 1.3, y: y)); path.addLine(to: CGPoint(x: x - 2.9, y: y))
            path.addEllipse(in: CGRect(x: x - 2.9, y: y - 2.9, width: 5.8, height: 5.8))
            path.move(to: CGPoint(x: x + 2.9, y: y)); path.addLine(to: CGPoint(x: 18.7, y: y))
        }
        return path.applying(.init(scaleX: rect.width / 20, y: rect.height / 20))
    }
}

private struct SidebarBubbleGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 3.2, y: 14.1))
        path.addCurve(to: CGPoint(x: 10, y: 1.6), control1: CGPoint(x: -1.7, y: 7.8), control2: CGPoint(x: 3.6, y: 1.6))
        path.addCurve(to: CGPoint(x: 18.9, y: 10.1), control1: CGPoint(x: 15.1, y: 1.6), control2: CGPoint(x: 18.9, y: 5.3))
        path.addCurve(to: CGPoint(x: 6.7, y: 17.8), control1: CGPoint(x: 18.9, y: 16.5), control2: CGPoint(x: 12.3, y: 20.7))
        path.addLine(to: CGPoint(x: 2.1, y: 18.2)); path.closeSubpath()
        return path.applying(.init(scaleX: rect.width / 20, y: rect.height / 20))
    }
}

private final class SearchPreviewFile {
    let url: URL
    let folder: URL

    init(_ attachment: ChatAttachment, bytes: Data) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "tora-search-" + UUID().uuidString, directoryHint: .isDirectory)
        var name = URL(fileURLWithPath: attachment.name).lastPathComponent
        if name.isEmpty || name == "." || name == ".." || name.utf8.count > 240 || name.contains("/") || name.contains("\\") || name.contains("\u{0}") {
            name = "document." + (UTType(mimeType: attachment.mimeType)?.preferredFilenameExtension ?? "bin")
        }
        folder = directory
        url = directory.appending(path: name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do { try bytes.write(to: url, options: [.atomic, .completeFileProtection]) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}
