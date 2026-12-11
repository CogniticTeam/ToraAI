import Foundation

/// Turns something shared from another app into a draft in a new conversation.
/// The person still reviews it, picks the model and taps Send; nothing is sent automatically.
@MainActor
enum SharedInboxReceiver {
    static func receive(_ item: SharedInboxItem, root: URL, model: AppModel) async {
        defer { SharedInbox.remove(item.id, root: root) }
        await model.newConversation()
        guard model.canUseAccount else { return }
        model.draft = String(item.draftText.prefix(SharedInbox.maximumTextCharacters))
        model.requestComposerFocus()
        let files = item.files.prefix(SharedInbox.maximumFiles).compactMap { SharedInbox.fileURL($0, of: item, root: root) }
        guard !files.isEmpty else { return }
        guard model.selectedModel?.media.canUpload == true else {
            model.banner = L10n.text("当前模型不支持附件，只带入了文字。换一个支持附件的模型后可重新分享。")
            return
        }
        let context = model.draftInputContext()
        for url in files {
            await model.importAttachment(from: url, context: context)
        }
    }
}
