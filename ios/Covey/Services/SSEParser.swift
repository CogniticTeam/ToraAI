import Foundation

struct SSEParser {
    private let maxEventBytes: Int
    private var line: [UInt8] = []
    private var dataBuffer = ""
    private var hasData = false
    private var eventBytes = 0
    private var skipLF = false
    private var isFirstLine = true
    private var isFinished = false
    private var hasFailed = false
    private var utf8Remaining = 0
    private var nextUTF8Minimum: UInt8 = 0x80
    private var nextUTF8Maximum: UInt8 = 0xBF

    init(maxEventBytes: Int = 1_048_576) {
        self.maxEventBytes = maxEventBytes
    }

    mutating func feed(_ data: Data) throws -> [String] {
        guard !isFinished, !hasFailed else { throw ChatError.invalidResponse(L10n.text("流式响应已结束或格式无效。")) }
        do {
            guard maxEventBytes > 0 else { throw ChatError.invalidResponse(L10n.text("流式响应大小限制无效。")) }
            var events: [String] = []
            for byte in data {
                try validateUTF8(byte)
                if skipLF {
                    skipLF = false
                    if byte == 0x0A { continue }
                }
                switch byte {
                case 0x0D:
                    try consumeLine(into: &events)
                    skipLF = true
                case 0x0A:
                    try consumeLine(into: &events)
                default:
                    // Count raw, non-delimiter bytes, including comments and ignored fields.
                    // Both an unfinished line and all lines in one event are bounded before appending.
                    guard line.count < maxEventBytes, eventBytes < maxEventBytes else {
                        throw ChatError.invalidResponse(L10n.text("流式响应事件过大。"))
                    }
                    line.append(byte)
                    eventBytes += 1
                }
            }
            return events
        } catch {
            hasFailed = true
            throw error
        }
    }

    mutating func finish() throws -> [String] {
        guard !hasFailed else { throw ChatError.invalidResponse(L10n.text("流式响应格式无效。")) }
        if isFinished { return [] }
        do {
            guard maxEventBytes > 0 else { throw ChatError.invalidResponse(L10n.text("流式响应大小限制无效。")) }
            guard utf8Remaining == 0 else { throw ChatError.invalidResponse(L10n.text("流式响应不是有效的 UTF-8。")) }
            var events: [String] = []
            if !line.isEmpty { try consumeLine(into: &events) }
            dispatch(into: &events)
            isFinished = true
            return events
        } catch {
            hasFailed = true
            throw error
        }
    }

    private mutating func consumeLine(into events: inout [String]) throws {
        guard utf8Remaining == 0 else { throw ChatError.invalidResponse(L10n.text("流式响应不是有效的 UTF-8。")) }
        var content = line[...]
        defer { line.removeAll(keepingCapacity: true) }
        if isFirstLine {
            isFirstLine = false
            // The SSE UTF-8 byte order mark is optional and only ignored at the start of the stream.
            if content.starts(with: [0xEF, 0xBB, 0xBF]) { content = content.dropFirst(3) }
        }
        if content.isEmpty {
            dispatch(into: &events)
            return
        }
        if content.first == 0x3A { return }
        let field: ArraySlice<UInt8>
        var value: ArraySlice<UInt8>
        if let colon = content.firstIndex(of: 0x3A) {
            field = content[..<colon]
            value = content[content.index(after: colon)...]
            if value.first == 0x20 { value = value.dropFirst() }
        } else {
            field = content
            value = []
        }
        // SSE syntax is ASCII bytes, not grapheme clusters: a combining mark may follow ':' or ' '.
        guard field.elementsEqual([0x64, 0x61, 0x74, 0x61]) else { return }
        guard let text = String(bytes: value, encoding: .utf8) else {
            throw ChatError.invalidResponse(L10n.text("流式响应不是有效的 UTF-8。"))
        }
        if hasData { dataBuffer.append("\n") }
        dataBuffer.append(text)
        hasData = true
    }

    private mutating func dispatch(into events: inout [String]) {
        if hasData { events.append(dataBuffer) }
        dataBuffer = ""
        hasData = false
        eventBytes = 0
    }

    private mutating func validateUTF8(_ byte: UInt8) throws {
        if utf8Remaining > 0 {
            guard byte >= nextUTF8Minimum, byte <= nextUTF8Maximum else {
                throw ChatError.invalidResponse(L10n.text("流式响应不是有效的 UTF-8。"))
            }
            utf8Remaining -= 1
            nextUTF8Minimum = 0x80
            nextUTF8Maximum = 0xBF
            return
        }
        nextUTF8Minimum = 0x80
        nextUTF8Maximum = 0xBF
        switch byte {
        case 0x00...0x7F:
            break
        case 0xC2...0xDF:
            utf8Remaining = 1
        case 0xE0:
            utf8Remaining = 2
            nextUTF8Minimum = 0xA0
        case 0xE1...0xEC, 0xEE...0xEF:
            utf8Remaining = 2
        case 0xED:
            utf8Remaining = 2
            nextUTF8Maximum = 0x9F
        case 0xF0:
            utf8Remaining = 3
            nextUTF8Minimum = 0x90
        case 0xF1...0xF3:
            utf8Remaining = 3
        case 0xF4:
            utf8Remaining = 3
            nextUTF8Maximum = 0x8F
        default:
            // Reject overlong encodings, surrogates, stray continuations, and values above U+10FFFF.
            throw ChatError.invalidResponse(L10n.text("流式响应不是有效的 UTF-8。"))
        }
    }
}
