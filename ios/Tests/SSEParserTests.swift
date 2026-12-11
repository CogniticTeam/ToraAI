import Foundation
import XCTest
@testable import CoveyChatCore

final class SSEParserTests: XCTestCase {
    func testChineseAndEmojiUTF8OneByteAtATime() throws {
        let input = "\u{FEFF}: handshake\r\ndata: 你好 👩🏽‍💻🧠\r\n\r\ndata: 第二段\n\n"
        var parser = SSEParser()
        var events: [String] = []
        for byte in input.utf8 {
            events += try parser.feed(Data([byte]))
        }
        events += try parser.finish()
        XCTAssertEqual(events, ["你好 👩🏽‍💻🧠", "第二段"])
    }

    func testEveryTwoChunkBoundaryUsesTheSameProductionParser() throws {
        let input = Array("\u{FEFF}: comment\r\nevent: message\r\ndata: 中文🧠\r\ndata: second\r\n\r\ndata: tail".utf8)
        for split in 0...input.count {
            var parser = SSEParser()
            var events = try parser.feed(Data(input[..<split]))
            events += try parser.feed(Data(input[split...]))
            events += try parser.finish()
            XCTAssertEqual(events, ["中文🧠\nsecond", "tail"], "Split at byte \(split)")
        }
    }

    func testMultilineDataCommentsIgnoredFieldsAndExactSpaceHandling() throws {
        let input = ": ping\nevent: completion\nid: 17\nretry: 2000\nDATA: ignored\ndata: first: with: colon\ndata:  second\ndata:\tthird\ndata\n:\n\n"
        var parser = SSEParser()
        let events = try parser.feed(Data(input.utf8))
        XCTAssertEqual(events, ["first: with: colon\n second\n\tthird\n"])
        XCTAssertEqual(try parser.finish(), [])
    }

    func testMixedCRLFCRAndLFIncludingSplitCRLF() throws {
        let bytes = Array("data: a\rdata: b\r\rdata: c\r\n\r\ndata: d\n\ndata: e\r\n\n".utf8)
        for chunkSize in 1...7 {
            var parser = SSEParser()
            var events: [String] = []
            var start = 0
            while start < bytes.count {
                let end = min(start + chunkSize, bytes.count)
                events += try parser.feed(Data(bytes[start..<end]))
                start = end
            }
            events += try parser.finish()
            XCTAssertEqual(events, ["a\nb", "c", "d", "e"], "Chunk size \(chunkSize)")
        }
    }

    func testEOFFlushesDataWithoutRequiringABlankLine() throws {
        let cases: [(String, [String])] = [
            ("", []),
            ("\n\r\n\r", []),
            (": comment only", []),
            ("event: ignored", []),
            ("\u{FEFF}", []),
            ("data: tail", ["tail"]),
            ("data: tail\n", ["tail"]),
            ("data: tail\r", ["tail"]),
            ("data: tail\r\n", ["tail"]),
            ("data", [""]),
            ("data:\n", [""]),
            ("data: one\ndata: two", ["one\ntwo"]),
            ("data:\ndata:", ["\n"]),
            ("data: one\n: trailing comment", ["one"])
        ]
        for (input, expected) in cases {
            var parser = SSEParser()
            var events = try parser.feed(Data(input.utf8))
            events += try parser.finish()
            XCTAssertEqual(events, expected, "Input: \(input.debugDescription)")
            XCTAssertEqual(try parser.finish(), [], "finish must not repeat the tail event")
        }
    }

    func testEmptyDataIsAnEventButCommentsAndOtherFieldsAreNot() throws {
        var parser = SSEParser()
        let input = "\n: ping\n\nevent: ignored\n\ndata:\n\ndata\n\ndata: \n\n"
        XCTAssertEqual(try parser.feed(Data(input.utf8)), ["", "", ""])
        XCTAssertEqual(try parser.finish(), [])
    }

    func testASCIIFieldDelimitersAreNotChangedByCombiningUnicodeScalars() throws {
        var parser = SSEParser()
        let input = "data:\u{0301}accent\ndata: \u{0301}space\ndata:  keep\n\n"
        XCTAssertEqual(try parser.feed(Data(input.utf8)), ["\u{0301}accent\n\u{0301}space\n keep"])
    }

    func testDONEAndJSONRemainUninterpretedData() throws {
        var parser = SSEParser()
        let input = "data: [DONE]\n\ndata: {\"choices\":[{\"delta\":\"text\"}]}\n\ndata: not JSON\n\n"
        XCTAssertEqual(try parser.feed(Data(input.utf8)), ["[DONE]", "{\"choices\":[{\"delta\":\"text\"}]}", "not JSON"])
        XCTAssertEqual(try parser.finish(), [])
    }

    func testUnterminatedLineIsBoundedBeforeEOF() throws {
        var parser = SSEParser(maxEventBytes: 16)
        XCTAssertEqual(try parser.feed(Data("data:".utf8)), [])
        XCTAssertEqual(try parser.feed(Data(String(repeating: "x", count: 11).utf8)), [])
        XCTAssertThrowsError(try parser.feed(Data("x".utf8))) { assertInvalidResponse($0) }

        var comment = SSEParser(maxEventBytes: 16)
        XCTAssertThrowsError(try comment.feed(Data((":" + String(repeating: "x", count: 16)).utf8))) { assertInvalidResponse($0) }
        var ignoredField = SSEParser(maxEventBytes: 16)
        XCTAssertThrowsError(try ignoredField.feed(Data(("id:" + String(repeating: "x", count: 16)).utf8))) { assertInvalidResponse($0) }
    }

    func testManySmallLinesCannotBypassEventLimit() throws {
        var parser = SSEParser(maxEventBytes: 16)
        XCTAssertEqual(try parser.feed(Data("data: a\ndata: b\n".utf8)), [])
        XCTAssertThrowsError(try parser.feed(Data("data: c\n\n".utf8))) { assertInvalidResponse($0) }

        var comments = SSEParser(maxEventBytes: 12)
        XCTAssertEqual(try comments.feed(Data(":12345\n:12345\n".utf8)), [])
        XCTAssertThrowsError(try comments.feed(Data(":".utf8))) { assertInvalidResponse($0) }
    }

    func testLimitResetsForEachEventAndAllowsExactBoundary() throws {
        var parser = SSEParser(maxEventBytes: 16)
        let event = "data:" + String(repeating: "x", count: 11) + "\n\n"
        let input = String(repeating: event, count: 100)
        let result = try parser.feed(Data(input.utf8))
        XCTAssertEqual(result, Array(repeating: String(repeating: "x", count: 11), count: 100))
        XCTAssertEqual(try parser.finish(), [])
    }

    func testLimitCountsUTF8BytesRatherThanCharacters() throws {
        var chinese = SSEParser(maxEventBytes: 9)
        XCTAssertEqual(try chinese.feed(Data("data: 你\n\n".utf8)), ["你"])
        var emoji = SSEParser(maxEventBytes: 9)
        XCTAssertThrowsError(try emoji.feed(Data("data: 🧠\n\n".utf8))) { assertInvalidResponse($0) }
    }

    func testRejectsMalformedUTF8ImmediatelyWithoutReplacementCharacters() throws {
        let malformed: [[UInt8]] = [
            [0xFF],
            [0x80],
            [0xC0, 0xAF],
            [0xC1, 0xBF],
            [0xE0, 0x80, 0xAF],
            [0xED, 0xA0, 0x80],
            [0xF0, 0x80, 0x80, 0xAF],
            [0xF4, 0x90, 0x80, 0x80],
            [0xF5, 0x80, 0x80, 0x80],
            [0xE2, 0x28, 0xA1]
        ]
        for bytes in malformed {
            var parser = SSEParser()
            _ = try parser.feed(Data("data: ".utf8))
            XCTAssertThrowsError(try parser.feed(Data(bytes))) { assertInvalidResponse($0) }
        }
    }

    func testIncompleteUTF8IsAllowedAcrossChunksButRejectedAtEOFOrNewline() throws {
        let incomplete: [[UInt8]] = [[0xC2], [0xE2, 0x82], [0xF0, 0x9F, 0x98]]
        for bytes in incomplete {
            var atEOF = SSEParser()
            _ = try atEOF.feed(Data("data: ".utf8))
            XCTAssertEqual(try atEOF.feed(Data(bytes)), [])
            XCTAssertThrowsError(try atEOF.finish()) { assertInvalidResponse($0) }

            var atNewline = SSEParser()
            _ = try atNewline.feed(Data("data: ".utf8))
            _ = try atNewline.feed(Data(bytes))
            XCTAssertThrowsError(try atNewline.feed(Data([0x0A]))) { assertInvalidResponse($0) }
        }
    }

    func testInvalidUTF8InCommentsOrIgnoredFieldsIsStillAnError() throws {
        for prefix in [": comment ", "event: ", "id: "] {
            var parser = SSEParser()
            _ = try parser.feed(Data(prefix.utf8))
            XCTAssertThrowsError(try parser.feed(Data([0xFF, 0x0A]))) { assertInvalidResponse($0) }
        }
    }

    func testValidReplacementCharacterAndUnicodeBoundaryArePreserved() throws {
        var parser = SSEParser()
        let text = "\u{FFFD}\u{10FFFF}"
        XCTAssertEqual(try parser.feed(Data("data: \(text)\n\n".utf8)), [text])
        XCTAssertEqual(try parser.finish(), [])
    }

    func testFinishedOrFailedParserCannotBeReused() throws {
        var finished = SSEParser()
        XCTAssertEqual(try finished.finish(), [])
        XCTAssertThrowsError(try finished.feed(Data("data: late\n\n".utf8))) { assertInvalidResponse($0) }

        var failed = SSEParser()
        XCTAssertThrowsError(try failed.feed(Data([0xFF]))) { assertInvalidResponse($0) }
        XCTAssertThrowsError(try failed.feed(Data("data: late\n\n".utf8))) { assertInvalidResponse($0) }
        XCTAssertThrowsError(try failed.finish()) { assertInvalidResponse($0) }
    }

    func testNonpositiveLimitsThrowProtocolErrorsInsteadOfTrapping() throws {
        for limit in [0, -1, Int.min] {
            var parser = SSEParser(maxEventBytes: limit)
            XCTAssertThrowsError(try parser.feed(Data())) { assertInvalidResponse($0) }
            var empty = SSEParser(maxEventBytes: limit)
            XCTAssertThrowsError(try empty.finish()) { assertInvalidResponse($0) }
        }
    }

    private func assertInvalidResponse(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard let chatError = error as? ChatError, case .invalidResponse = chatError else {
            XCTFail("Expected ChatError.invalidResponse, got \(error)", file: file, line: line)
            return
        }
    }
}
