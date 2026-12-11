import SwiftUI
import UIKit
import Photos
import UniformTypeIdentifiers

struct ChatImageViewer: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let initial: ChatImageReference
    let gallery: [ChatImageReference]?
    @State private var selection: String
    @State private var items: [ChatImageReference] = []
    @State private var data: Data?
    @State private var owner = ""
    @State private var chromeVisible = true
    @State private var busy = false
    @State private var notice: String?
    @State private var windowGeometry: AppWindowGeometry?
    @State private var shareFile: URL?
    @State private var sharing = false
    @State private var exporting = false
    @State private var exportDocument: ImageExportDocument?

    init(initial: ChatImageReference, gallery: [ChatImageReference]? = nil) {
        self.initial = initial
        self.gallery = gallery
        _selection = State(initialValue: initial.id)
    }
    private var current: ChatImageReference { items.first { $0.id == selection } ?? initial }
    private var selectedIndex: Int { items.firstIndex { $0.id == selection } ?? 0 }
    private var ready: Bool { data != nil && !busy && model.canUseAccount && owner == model.owner }

    var body: some View {
        GeometryReader { geometry in
            let expandedPhone = windowGeometry?.isExpandedPhone == true
            let trailing = expandedPhone ? 0 : max(geometry.safeAreaInsets.trailing, CGFloat(windowGeometry?.trailingInset ?? 0))
            let leading = expandedPhone ? 0 : max(geometry.safeAreaInsets.leading, CGFloat(windowGeometry?.leadingInset ?? 0))
            let closeClearance = expandedPhone ? CGFloat(windowGeometry?.headerClearance(columnStart: 0, columnWidth: windowGeometry?.width ?? 0).leading ?? 0) : 0
            ZStack {
                Color.black.ignoresSafeArea()
                TabView(selection: $selection) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        ImageViewerPage(reference: item, isActive: abs(index - selectedIndex) <= 1, onTap: toggleChrome).tag(item.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
                .accessibilityIdentifier("image-viewer-gallery")
                if chromeVisible {
                    VStack {
                        LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom).frame(height: 150)
                        Spacer()
                        LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom).frame(height: 175)
                    }.ignoresSafeArea().allowsHitTesting(false)
                    VStack(alignment: .trailing, spacing: 18) {
                        HStack(spacing: 12) {
                            Button { CoveyHaptics.tap(); dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                                .buttonStyle(ViewerGlassStyle()).accessibilityLabel(L10n.text("关闭"))
                                .accessibilityIdentifier("image-viewer-close")
                            Spacer()
                        }
                        .padding(.leading, closeClearance)
                        Spacer()
                        ZStack(alignment: .bottom) {
                        HStack(alignment: .top) {
                            Button { CoveyHaptics.tap(); share() } label: {
                                VStack(spacing: 8) {
                                    Image(systemName: "square.and.arrow.up").font(.system(size: 22)).frame(width: 52, height: 52)
                                        .glassEffect(.regular.tint(.white.opacity(0.07)).interactive(), in: Circle())
                                    Text(L10n.text("分享")).font(.footnote.weight(.medium))
                                }
                                .foregroundStyle(.white).frame(minWidth: 64, minHeight: 80).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(!ready)
                                .accessibilityIdentifier("image-viewer-share")
                            Spacer()
                            trailingActions
                        }
                        if items.count > 1 {
                            Text("\(selectedIndex + 1) / \(items.count)")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.white)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .glassEffect(.regular, in: Capsule()).accessibilityIdentifier("image-viewer-counter")
                                .allowsHitTesting(false)
                        }
                        }
                    }
                    .padding(.leading, 20 + leading).padding(.trailing, 20 + trailing)
                    .padding(.top, 12)
                    .padding(.bottom, 14)
                    .transition(.opacity)
                }
                if let notice {
                    Text(notice).font(.callout).multilineTextAlignment(.center)
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .foregroundStyle(.white).glassEffect(.regular, in: Capsule())
                        .frame(maxWidth: 320).frame(maxHeight: .infinity, alignment: .top).padding(.top, 84)
                        .allowsHitTesting(false).transition(.opacity).accessibilityIdentifier("image-viewer-notice")
                }
            }
            .background(WindowGeometryReader { windowGeometry = $0 }.frame(width: 0, height: 0))
        }
        .ignoresSafeArea(.container, edges: .horizontal)
        .preferredColorScheme(.dark)
        .onAppear {
            owner = model.owner
            var gallery = self.gallery ?? model.conversationImages
            if !gallery.contains(where: { $0.id == initial.id }) { gallery.append(initial) }
            var seen = Set<String>()
            items = gallery.filter { seen.insert($0.id).inserted }
        }
        .task(id: selection) {
            data = nil
            let requested = current, requestedOwner = model.owner
            if let bytes = try? await model.imageData(requested), !Task.isCancelled, selection == requested.id, model.owner == requestedOwner { data = bytes }
        }
        .task(id: notice) {
            guard notice != nil else { return }
            do { try await Task.sleep(for: .seconds(2)); try Task.checkCancellation() } catch { return }
            withAnimation(.easeOut(duration: reduceMotion ? 0.1 : 0.3)) { notice = nil }
        }
        .onChange(of: model.owner) { _, _ in data = nil; dismiss() }
        .onChange(of: model.canUseAccount) { _, allowed in if !allowed { data = nil; dismiss() } }
        .sheet(isPresented: $sharing, onDismiss: cleanupShare) {
            if let shareFile { ImageShareSheet(url: shareFile) { sharing = false } }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .jpeg, defaultFilename: "Covey-image") { result in
            switch result {
            case .success: showNotice(L10n.text("已保存"))
            case .failure(let error): if (error as NSError).code != NSUserCancelledError { model.show(error) }
            }
            exportDocument = nil
        }
        .onDisappear { if !sharing { cleanupShare() } }
    }

    private var trailingActions: some View {
        HStack(spacing: 3) {
            Menu {
                Button(L10n.text("保存到相册"), systemImage: "square.and.arrow.down") { savePhoto() }
                Button(L10n.text("存储到文件"), systemImage: "folder") {
                    exportDocument = ImageExportDocument(data: data ?? Data()); exporting = true; CoveyHaptics.tap()
                }
                Button(L10n.text("复制图片"), systemImage: "doc.on.doc") {
                    if let data, let image = UIImage(data: data) {
                        UIPasteboard.general.image = image; showNotice(L10n.text("已复制")); CoveyHaptics.tap()
                    }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Circle())
            }
            .accessibilityLabel(L10n.text("更多选项")).accessibilityIdentifier("image-viewer-more")
            Rectangle().fill(.white.opacity(0.16)).frame(width: 0.5, height: 20)
            Button { savePhoto() } label: {
                Group {
                    if busy { ProgressView().tint(.white) }
                    else { Image(systemName: "arrow.down.to.line") }
                }
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.1), in: Circle()).contentShape(Circle())
            }
            .accessibilityLabel(L10n.text("保存到相册")).accessibilityIdentifier("image-viewer-save")
        }
        .buttonStyle(.plain).font(.system(size: 19, weight: .medium)).foregroundStyle(.white)
        .padding(4).glassEffect(.regular.tint(.white.opacity(0.07)).interactive(), in: Capsule())
        .disabled(!ready)
    }

    private func toggleChrome() { withAnimation(.easeInOut(duration: reduceMotion ? 0.1 : 0.2)) { chromeVisible.toggle() } }
    private func showNotice(_ value: String) { withAnimation(.easeIn(duration: 0.2)) { notice = value } }
    private func cleanupShare() {
        if let shareFile { try? FileManager.default.removeItem(at: shareFile.deletingLastPathComponent()) }
        shareFile = nil
    }
    private func share() {
        guard ready, let data else { return }
        do {
            cleanupShare()
            let folder = FileManager.default.temporaryDirectory.appending(path: "tora-image-" + UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = folder.appending(path: "Covey-image.jpg")
            do { try data.write(to: file, options: [.atomic, .completeFileProtection]) }
            catch { try? FileManager.default.removeItem(at: folder); throw error }
            shareFile = file; sharing = true
        } catch { model.show(error) }
    }
    private func savePhoto() {
        guard ready, let data else { return }
        CoveyHaptics.tap(); busy = true
        let expectedOwner = model.owner
        Task { @MainActor in
            defer { busy = false }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard expectedOwner == model.owner, model.canUseAccount else { return }
            guard status == .authorized || status == .limited else { showNotice(L10n.text("请在系统设置中允许保存图片到相册。")); return }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let options = PHAssetResourceCreationOptions(); options.originalFilename = "Covey-image.jpg"
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: options)
                }
                if model.owner == expectedOwner { showNotice(L10n.text("已保存到相册")) }
            } catch { if model.owner == expectedOwner { model.show(error) } }
        }
    }
}

private struct ViewerGlassStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 18)).foregroundStyle(.white)
            .contentShape(Rectangle())
            .glassEffect(.regular.tint(.white.opacity(0.07)).interactive(), in: Circle())
            .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.65 : 1)
    }
}

private struct ImageViewerPage: View {
    @EnvironmentObject private var model: AppModel
    let reference: ChatImageReference
    let isActive: Bool
    var onTap: () -> Void
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let image { ZoomableChatImage(image: image, onTap: onTap) }
            else if !failed { ProgressView().tint(.white) }
        }
        .task(id: model.owner + reference.id + (isActive ? ":load" : ":idle")) {
            image = nil; failed = false
            guard isActive else { return }
            let owner = model.owner
            do {
                let data = try await model.imageData(reference); try Task.checkCancellation()
                guard model.owner == owner, model.canUseAccount else { return }
                guard let value = UIImage(data: data) else { failed = true; model.showError(); return }
                image = value
            } catch { if !Task.isCancelled, model.owner == owner { failed = true; model.show(error) } }
        }
        .onChange(of: model.owner) { _, _ in image = nil }
    }
}

private struct ZoomableChatImage: UIViewRepresentable {
    let image: UIImage
    var onTap: () -> Void
    func makeUIView(context: Context) -> ZoomImageScrollView {
        let view = ZoomImageScrollView(); view.setImage(image); view.onTap = onTap; return view
    }
    func updateUIView(_ view: ZoomImageScrollView, context: Context) { view.onTap = onTap; if view.imageView.image !== image { view.setImage(image) } }
}

private final class ZoomImageScrollView: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()
    var onTap: (() -> Void)?
    private var measuredSize = CGSize.zero
    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self; minimumZoomScale = 1; maximumZoomScale = 5
        showsHorizontalScrollIndicator = false; showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never; backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit; imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = L10n.text("图片预览"); imageView.accessibilityIdentifier = "image-viewer-image"
        addSubview(imageView)
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:))); double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(singleTap)); single.require(toFail: double)
        addGestureRecognizer(single); addGestureRecognizer(double)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func setImage(_ image: UIImage) { imageView.image = image; measuredSize = .zero; setNeedsLayout() }
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != measuredSize, bounds.width > 0, bounds.height > 0, let image = imageView.image {
            measuredSize = bounds.size; zoomScale = 1
            let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            imageView.frame = CGRect(origin: .zero, size: size); contentSize = size
        }
        centerImage()
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }
    private func centerImage() {
        let horizontal = max(0, (bounds.width - contentSize.width) / 2), vertical = max(0, (bounds.height - contentSize.height) / 2)
        let insets = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        if contentInset != insets { contentInset = insets }
        imageView.accessibilityValue = "\(Int(zoomScale * 100))%"
    }
    @objc private func singleTap() { onTap?() }
    @objc private func doubleTap(_ tap: UITapGestureRecognizer) {
        let target: CGFloat = zoomScale > 1.05 ? 1 : 2.5
        let point = tap.location(in: imageView), size = CGSize(width: bounds.width / target, height: bounds.height / target)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: !UIAccessibility.isReduceMotionEnabled)
        CoveyHaptics.tap()
    }
}

private struct ImageShareSheet: UIViewControllerRepresentable {
    let url: URL
    var completion: () -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let view = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        view.view.accessibilityIdentifier = "image-share-sheet"
        view.completionWithItemsHandler = { _, _, _, _ in completion() }
        return view
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct ImageExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.jpeg] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
