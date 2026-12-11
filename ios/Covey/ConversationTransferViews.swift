import SwiftUI
import UniformTypeIdentifiers
import CoreText

struct ConversationTransferView: View {
    @EnvironmentObject private var model: AppModel
    @State private var all = true
    @State private var format = "json"
    @State private var importing = false
    @State private var exporting = false
    @State private var document: BinaryExportDocument?
    @State private var busy = false
    private var contentType: UTType { format == "pdf" ? .pdf : format == "md" ? UTType(filenameExtension: "md") ?? .plainText : .json }
    var body: some View {
        Form {
            Section {
                Toggle(L10n.text("导出全部会话"), isOn: $all)
                Picker(L10n.text("格式"), selection: $format) {
                    Text("JSON").tag("json"); Text("Markdown").tag("md"); Text("PDF").tag("pdf")
                }
                Button {
                    busy = true
                    Task { @MainActor in
                        defer { busy = false }
                        do {
                            let records = try await model.exportConversationRecords(all: all)
                            let data: Data
                            if format == "json" { data = try await model.exportConversationArchive(records) }
                            else if format == "pdf" { data = TranscriptPDF.render(ConversationTransfer.markdown(records)) }
                            else { data = Data(ConversationTransfer.markdown(records).utf8) }
                            document = BinaryExportDocument(data: data); exporting = true
                        } catch { model.show(error) }
                    }
                } label: { Label(L10n.text("导出聊天记录"), systemImage: "square.and.arrow.up") }
                .disabled(busy || (!all && model.conversation == nil))
            }
            Section {
                Button { importing = true } label: { Label(L10n.text("导入聊天记录"), systemImage: "square.and.arrow.down") }.disabled(busy)
            }
            if busy { ProgressView() }
        }
        .navigationTitle(L10n.text("导入与导出"))
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText, UTType(filenameExtension: "jsonl") ?? .data]) { result in
            guard case .success(let url) = result else {
                if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError { model.show(error) }
                return
            }
            busy = true
            Task { @MainActor in
                defer { busy = false }
                let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                do {
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max
                    guard size <= ConversationTransfer.maximumBytes else { throw ChatError.invalidResponse(L10n.text("单次导入最大 64 MB。")) }
                    let data = try Data(contentsOf: url)
                    try await model.importConversationArchive(data)
                } catch { model.show(error) }
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: contentType, defaultFilename: "Covey-conversations") { result in
            document = nil
            if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError { model.show(error) }
        }
        .interactiveDismissDisabled(busy)
    }
}

enum TranscriptPDF {
    static func render(_ text: String) -> Data {
        let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = 4
        let source = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.black, .paragraphStyle: paragraph])
        let setter = CTFramesetterCreateWithAttributedString(source)
        return renderer.pdfData { context in
            var offset = 0
            while offset < source.length {
                context.beginPage(); let canvas = context.cgContext
                canvas.saveGState(); canvas.translateBy(x: 0, y: bounds.height); canvas.scaleBy(x: 1, y: -1)
                let path = CGPath(rect: bounds.insetBy(dx: 36, dy: 40), transform: nil)
                let frame = CTFramesetterCreateFrame(setter, CFRange(location: offset, length: 0), path, nil)
                CTFrameDraw(frame, canvas); canvas.restoreGState()
                let range = CTFrameGetVisibleStringRange(frame)
                guard range.length > 0 else { break }; offset += range.length
            }
            if source.length == 0 { context.beginPage() }
        }
    }
}
