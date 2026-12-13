import ActivityKit
import AppIntents
import Foundation

/// Shared by the app (which starts and updates the activity) and the widget extension (which draws it).
/// All visible text is localized by the app and carried in here, so the extension needs no string tables.
struct CoveyReplyActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case preparing, writing, complete, stopped, failed }
        var phase: Phase
        /// One short line, e.g. "Writing · 1,204 characters".
        var status: String
        var endedAt: Date?
        /// The latest part of the reply, shown in the expanded Dynamic Island. Optional so older payloads still decode.
        var preview: String? = nil
        /// A two-to-three character state for the compact island: "思考中", "输出中" or "已完成" (localized).
        var label: String? = nil

        var isRunning: Bool { phase == .preparing || phase == .writing }
    }

    var generationID: String
    var conversationID: String
    var title: String
    var modelName: String
    var startedAt: Date
    var stopLabel: String
    var openLabel: String

    var openURL: URL? { URL(string: "cognitic-tora://conversation/" + conversationID) }
}

/// The Stop button on the Live Activity. It runs in the app's process, which owns the reply.
struct StopCoveyReplyIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "停止回答"
    static var isDiscoverable: Bool { false }

    @Parameter(title: "回答") var generationID: String

    init() {}
    init(generationID: String) { self.generationID = generationID }

    @MainActor func perform() async throws -> some IntentResult {
        CoveyReplyActivityControl.stop?(generationID)
        return .result()
    }
}

@MainActor
enum CoveyReplyActivityControl {
    /// Set by the app; never set inside the widget extension.
    static var stop: ((String) -> Void)?
}
