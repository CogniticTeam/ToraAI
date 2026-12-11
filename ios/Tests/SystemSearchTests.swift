import Foundation
import XCTest
@testable import CoveyChatCore

final class SystemSearchTests: XCTestCase {
    func testIdentifierRoundTripsForTheSameOwner() {
        let scope = ChatPreferences.scope("owner@example.invalid")
        let id = UUID()
        XCTAssertEqual(SystemSearch.conversation(from: SystemSearch.identifier(scope: scope, conversation: id), scope: scope), id)
    }

    func testAnotherOwnersResultIsIgnored() {
        let id = UUID()
        let identifier = SystemSearch.identifier(scope: ChatPreferences.scope("a@example.invalid"), conversation: id)
        XCTAssertNil(SystemSearch.conversation(from: identifier, scope: ChatPreferences.scope("b@example.invalid")))
    }

    func testMalformedIdentifiersAreIgnored() {
        let scope = ChatPreferences.scope("owner@example.invalid")
        for identifier in ["", scope, scope + ":", scope + ":not-a-uuid", UUID().uuidString] {
            XCTAssertNil(SystemSearch.conversation(from: identifier, scope: scope), identifier)
        }
    }
}
