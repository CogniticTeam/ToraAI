import SwiftUI

struct ReplyFeedbackView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let messageID: UUID
    let reporting: Bool
    @State private var reasons: Set<ReplyFeedbackReason>
    @State private var comment: String
    @State private var submitting = false
    @State private var work: Task<Void, Never>?

    init(messageID: UUID, initial: ReplyFeedback?, reporting: Bool = false) {
        self.reporting = reporting
        self.messageID = messageID
        _reasons = State(initialValue: Set(reporting ? [.unsafe] : initial?.reasons ?? []))
        _comment = State(initialValue: initial?.comment ?? "")
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { reasonButtons }.fixedSize(horizontal: true, vertical: false)
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) { reasonButtons }
                    }
                    ZStack(alignment: .topLeading) {
                        if comment.isEmpty {
                            Text(L10n.text("我们想知道你对此回答不满意的原因，你认为更好的回答是什么？"))
                                .foregroundStyle(CoveyColor.stone).padding(16).allowsHitTesting(false)
                        }
                        TextEditor(text: $comment).scrollContentBackground(.hidden).padding(10)
                            .accessibilityLabel(L10n.text("反馈内容"))
                            .accessibilityIdentifier("reply-feedback-comment")
                    }
                    .frame(height: 150)
                    .background(CoveyColor.card, in: RoundedRectangle(cornerRadius: 18))
                    Text(L10n.text("反馈将连同当前问题与回答文本发送给团队。"))
                        .font(.caption).foregroundStyle(CoveyColor.stone)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(action: submit) {
                        HStack(spacing: 8) {
                            if submitting { ProgressView().tint(CoveyColor.accentForeground) }
                            Text(L10n.text("提交")).font(.body.weight(.semibold))
                        }
                        .foregroundStyle(CoveyColor.accentForeground)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(CoveyColor.accent, in: Capsule())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("reply-feedback-submit")
                    .disabled(submitting || !model.canUseAccount || (reasons.isEmpty && comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }.padding(20)
            }
            .background(CoveyColor.paper)
            .navigationTitle(reporting ? L10n.text("举报内容") : L10n.text("反馈")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { CoveyHaptics.tap(); dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(ChromeButtonStyle()).accessibilityLabel(L10n.text("关闭")).disabled(submitting)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .coveyFeedback()
        }
        .interactiveDismissDisabled(submitting)
        .onChange(of: comment) { _, value in
            if value.unicodeScalars.count > 2000 { comment = String(value.unicodeScalars.prefix(2000)) }
        }
        .onDisappear { work?.cancel() }
        .background { KeyboardDismissRegion().allowsHitTesting(false).accessibilityHidden(true) }
    }
    private var reasonButtons: some View {
        ForEach(ReplyFeedbackReason.allCases, id: \.self) { reason in
            Button {
                CoveyHaptics.selection()
                if reasons.contains(reason) { reasons.remove(reason) } else { reasons.insert(reason) }
            } label: {
                Text(reason.title).font(.footnote.weight(.medium)).foregroundStyle(CoveyColor.ink)
                    .padding(.horizontal, 10).frame(minHeight: 44)
                    .background(reasons.contains(reason) ? CoveyColor.mist : CoveyColor.paper, in: RoundedRectangle(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).stroke(CoveyColor.line, lineWidth: 0.7) }
            }
            .buttonStyle(.plain).accessibilityAddTraits(reasons.contains(reason) ? .isSelected : [])
            .disabled(submitting)
        }
    }
    private func submit() {
        guard !submitting else { return }
        CoveyHaptics.tap(); submitting = true
        let selected = ReplyFeedbackReason.allCases.filter { reasons.contains($0) }
        work = Task { @MainActor in
            defer { submitting = false }
            do {
                if reporting { try await model.submitContentReport(messageID: messageID, comment: comment) }
                else { try await model.submitReplyFeedback(messageID: messageID, rating: -1, reasons: selected, comment: comment) }
                CoveyHaptics.success(); dismiss(); model.banner = reporting ? L10n.text("举报已提交") : L10n.text("反馈已提交")
            } catch {
                if !(error is CancellationError), (error as? URLError)?.code != .cancelled { model.show(error) }
            }
        }
    }
}
