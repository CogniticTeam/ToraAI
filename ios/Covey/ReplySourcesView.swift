import SwiftUI

struct ReplySourcesView: View {
    @Environment(\.dismiss) private var dismiss
    let citations: [ChatCitation]
    var body: some View {
        NavigationStack {
            List(Array(citations.enumerated()), id: \.offset) { index, citation in
                if let url = citation.safeURL {
                    Link(destination: url) {
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(CoveyColor.stone)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(citation.title.isEmpty ? url.host ?? citation.url : citation.title).foregroundStyle(CoveyColor.ink)
                                Text(url.host ?? citation.url).font(.caption).foregroundStyle(CoveyColor.stone)
                            }
                        }.padding(.vertical, 6)
                    }
                    .accessibilityLabel(citation.title.isEmpty ? citation.url : citation.title)
                    .accessibilityRemoveTraits(.isButton)
                    .accessibilityAddTraits(.isLink)
                    .simultaneousGesture(TapGesture().onEnded { CoveyHaptics.tap() })
                }
            }
            .scrollContentBackground(.hidden).background(CoveyColor.paper)
            .navigationTitle(L10n.text("参考来源")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { CoveyHaptics.tap(); dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(ChromeButtonStyle()).accessibilityLabel(L10n.text("关闭"))
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
    }
}

struct ReplySourceIcon: View {
    let citation: ChatCitation
    private var url: URL? {
        guard let host = citation.safeURL?.host else { return nil }
        return URL(string: "https://cdn.deepseek.com/site-icons/")?.appending(path: host)
    }
    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image { image.resizable().scaledToFit() }
            else { Image(systemName: "globe").resizable().scaledToFit().foregroundStyle(CoveyColor.stone) }
        }
        .frame(width: 18, height: 18).padding(2)
        .background(CoveyColor.paper, in: Circle()).clipShape(Circle()).accessibilityHidden(true)
    }
}
