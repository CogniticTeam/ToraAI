import Foundation
import XCTest
@testable import CoveyChatCore

final class AppLinkTests: XCTestCase {
    func testOpensTheEventFromTheRegisteredSchemeAndWebsite() throws {
        for address in [
            "cognitic-tora://event/iphone-duo",
            "https://cogniticteam.com/event/iphone-duo",
            "https://COGNITICTEAM.COM:443/event/iphone-duo?utm_source=share"
        ] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertTrue(AppLink.opensIPhoneDuoEvent(url), address)
        }
    }

    func testIgnoresDifferentOriginsAndPaths() throws {
        for address in [
            "http://cogniticteam.com/event/iphone-duo",
            "https://cogniticteam.com.example.invalid/event/iphone-duo",
            "https://www.cogniticteam.com/event/iphone-duo",
            "https://cogniticteam.com:8443/event/iphone-duo",
            "https://user@cogniticteam.com/event/iphone-duo",
            "https://cogniticteam.com/products/tora-app/",
            "https://cogniticteam.com/event/iphone-duo-extra",
            "cognitic-tora://event/iphone-duo?unexpected=1"
        ] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertFalse(AppLink.opensIPhoneDuoEvent(url), address)
        }
    }

    func testOpensSubscriptionOnlyFromTheExactEventLink() throws {
        XCTAssertTrue(AppLink.opensSubscription(try XCTUnwrap(URL(string: "cognitic-tora://event/subscription"))))
        for address in [
            "cognitic-tora://event/subscription?unexpected=1",
            "cognitic-tora://event/subscriptions",
            "cognitic-tora://event/iphone-duo",
            "https://cogniticteam.com/event/subscription"
        ] {
            XCTAssertFalse(AppLink.opensSubscription(try XCTUnwrap(URL(string: address))), address)
        }
    }

    func testConversationLinkFromTheLiveActivity() throws {
        let id = UUID()
        XCTAssertEqual(AppLink.conversation(try XCTUnwrap(URL(string: "cognitic-tora://conversation/\(id.uuidString)"))), id)
        for address in [
            "cognitic-tora://conversation/",
            "cognitic-tora://conversation/not-a-uuid",
            "cognitic-tora://conversation/\(id.uuidString)/extra",
            "cognitic-tora://conversation/\(id.uuidString)?x=1",
            "https://cogniticteam.com/conversation/\(id.uuidString)",
            "cognitic-tora://event/subscription"
        ] {
            XCTAssertNil(AppLink.conversation(try XCTUnwrap(URL(string: address))), address)
        }
    }
}
