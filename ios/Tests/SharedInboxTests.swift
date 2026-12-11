import Foundation
import XCTest
@testable import CoveyChatCore

final class SharedInboxTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        let base = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        root = base.appendingPathComponent("SharedInboxTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func item(prompt: String = "", texts: [String] = [], urls: [String] = [], files: [SharedInboxItem.File] = [],
                      createdAt: Date = Date()) -> SharedInboxItem {
        SharedInboxItem(id: UUID(), createdAt: createdAt, prompt: prompt, texts: texts, urls: urls, files: files)
    }

    func testDraftPutsTheRequestFirstAndDropsDuplicates() {
        let shared = item(prompt: "  总结一下 ", texts: ["第一段", " 第一段 ", "https://example.com/a 很好"],
                          urls: ["https://example.com/a", "https://example.com/b"])
        XCTAssertEqual(shared.draftText, "总结一下\n\n第一段\n\nhttps://example.com/a 很好\n\nhttps://example.com/b")
        XCTAssertEqual(item(texts: ["只有内容"]).draftText, "只有内容")
        XCTAssertEqual(item(prompt: "只有要求").draftText, "只有要求")
    }

    func testWrittenItemReadsBackAndIsPending() throws {
        let shared = item(prompt: "看看", urls: ["https://example.com"])
        try SharedInbox.write(shared, root: root)
        XCTAssertEqual(SharedInbox.read(shared.id, root: root), shared)
        XCTAssertEqual(SharedInbox.pending(root: root).map(\.id), [shared.id])
        SharedInbox.remove(shared.id, root: root)
        XCTAssertTrue(SharedInbox.pending(root: root).isEmpty)
    }

    func testExpiredAndUnreadableSharesAreRemoved() throws {
        let old = item(texts: ["旧"], createdAt: Date().addingTimeInterval(-SharedInbox.lifetime - 1))
        try SharedInbox.write(old, root: root)
        let junk = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: junk, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: junk.appendingPathComponent("manifest.json"))
        XCTAssertTrue(SharedInbox.pending(root: root).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: SharedInbox.folder(for: old.id, root: root).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: junk.path))
    }

    func testFilesOutsideTheItemFolderAreRejected() throws {
        let shared = item(files: [SharedInboxItem.File(storedName: "a.png", displayName: "a.png")])
        try SharedInbox.write(shared, root: root)
        let folder = SharedInbox.folder(for: shared.id, root: root)
        try Data([1]).write(to: folder.appendingPathComponent("a.png"))
        try Data([1]).write(to: root.appendingPathComponent("outside.png"))
        XCTAssertNotNil(SharedInbox.fileURL(shared.files[0], of: shared, root: root))
        for name in ["../outside.png", "sub/a.png", "missing.png", "manifest.json/.."] {
            XCTAssertNil(SharedInbox.fileURL(SharedInboxItem.File(storedName: name, displayName: name), of: shared, root: root), name)
        }
    }

    func testShareLinksRoundTripAndRejectOtherShapes() {
        let id = UUID()
        XCTAssertEqual(SharedInbox.id(from: SharedInbox.link(for: id)), id)
        for text in ["cognitic-tora://share/", "cognitic-tora://share/x", "cognitic-tora://share/\(id)/more",
                     "cognitic-tora://share/\(id)?a=1", "cognitic-tora://event/\(id)", "https://share/\(id)"] {
            XCTAssertNil(SharedInbox.id(from: URL(string: text)!), text)
        }
    }
}
