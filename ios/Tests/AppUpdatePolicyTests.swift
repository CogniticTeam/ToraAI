import Foundation
import XCTest
@testable import CoveyChatCore

final class AppUpdatePolicyTests: XCTestCase {
    func testVersionsCompareNumerically() throws {
        XCTAssertEqual(AppVersion("1.1"), AppVersion("1.1.0"))
        XCTAssertLessThan(try XCTUnwrap(AppVersion("1.9")), try XCTUnwrap(AppVersion("1.10")))
        XCTAssertLessThan(try XCTUnwrap(AppVersion("1.1")), try XCTUnwrap(AppVersion("1.1.1")))
        XCTAssertGreaterThan(try XCTUnwrap(AppVersion("2.0")), try XCTUnwrap(AppVersion("1.99.99")))
        for bad in ["", "v1.2", "1..2", "1.2.", "1.2.3.4.5", "1.-2", "１.２"] { XCTAssertNil(AppVersion(bad), bad) }
    }

    func testRequiresTheAppStoreVersionByDefault() throws {
        let store = AppStoreRelease(version: "1.2", trackID: 6835101484)
        let required = try XCTUnwrap(AppUpdateRule.evaluate(installed: "1.1", policy: .fallback, store: store))
        XCTAssertEqual(required.requiredVersion, "1.2")
        XCTAssertEqual(required.storeURL.absoluteString, "itms-apps://apps.apple.com/app/id6835101484")
        XCTAssertNil(AppUpdateRule.evaluate(installed: "1.2", policy: .fallback, store: store))
        XCTAssertNil(AppUpdateRule.evaluate(installed: "1.3", policy: .fallback, store: store), "TestFlight/审核版本高于商店版本")
        XCTAssertNil(AppUpdateRule.evaluate(installed: "1.1", policy: .fallback, store: nil), "查不到商店版本时不拦截")
        XCTAssertNil(AppUpdateRule.evaluate(installed: nil, policy: .fallback, store: store))
    }

    func testMinimumVersionWorksWithoutRequiringLatest() throws {
        let policy = AppVersionPolicy(minimumVersion: "1.1.5", requireLatest: false, message: "  请更新  ")
        let store = AppStoreRelease(version: "1.3", trackID: 1)
        let required = try XCTUnwrap(AppUpdateRule.evaluate(installed: "1.1", policy: policy, store: store))
        XCTAssertEqual(required.requiredVersion, "1.3")
        XCTAssertEqual(required.message, "请更新")
        XCTAssertNil(AppUpdateRule.evaluate(installed: "1.2", policy: policy, store: store), "高于最低版本即可使用")
        XCTAssertEqual(AppUpdateRule.evaluate(installed: "1.1", policy: policy, store: nil)?.requiredVersion, "1.1.5")
        XCTAssertNil(AppUpdateRule.evaluate(installed: "1.1", policy: .init(minimumVersion: nil, requireLatest: false, message: nil), store: store))
    }

    func testCheckerUsesServerRuleAndAppStore() async {
        let checker = AppUpdateChecker(serviceBases: ["https://api.example.invalid"], bundleID: "com.cogniticteam.tora",
                                       installedVersion: "1.1", region: "CN") { request in
            let url = request.url!.absoluteString
            if url.hasPrefix("https://api.example.invalid/mobile/app-version?platform=ios") {
                return Self.response(#"{"platform":"ios","minimumVersion":null,"requireLatest":true,"message":null,"updatedAt":null}"#, url: request.url!)
            }
            if url.contains("country=cn") { return Self.response(#"{"resultCount":0,"results":[]}"#, url: request.url!) }
            if url.hasPrefix("https://itunes.apple.com/lookup?bundleId=com.cogniticteam.tora") {
                return Self.response(#"{"resultCount":1,"results":[{"version":"1.2","trackId":6835101484,"bundleId":"com.cogniticteam.tora"}]}"#, url: request.url!)
            }
            throw URLError(.unsupportedURL)
        }
        let outcome = await checker.check()
        guard case let .decided(requirement?) = outcome else { return XCTFail("expected an update requirement, got \(outcome)") }
        XCTAssertEqual(requirement.requiredVersion, "1.2")
    }

    func testCheckerFailsOpenWhenOffline() async {
        let offline = AppUpdateChecker(serviceBases: ["https://api.example.invalid"], installedVersion: "1.0", region: "US") { _ in
            throw URLError(.notConnectedToInternet)
        }
        let outcome = await offline.check()
        XCTAssertEqual(outcome, .unknown)
    }

    func testServerCanSwitchTheRuleOff() async {
        let checker = AppUpdateChecker(serviceBases: ["https://api.example.invalid"], installedVersion: "1.0", region: nil) { request in
            if request.url!.host == "api.example.invalid" {
                return Self.response(#"{"minimumVersion":null,"requireLatest":false}"#, url: request.url!)
            }
            throw URLError(.notConnectedToInternet)
        }
        let outcome = await checker.check()
        XCTAssertEqual(outcome, .decided(nil))
    }

    func testServerWithoutTheRouteFallsBackToTheAppStore() async {
        let checker = AppUpdateChecker(serviceBases: ["https://api.example.invalid"], installedVersion: "1.0", region: nil) { request in
            if request.url!.host == "api.example.invalid" { return Self.response(#"{"detail":"Not Found"}"#, url: request.url!, status: 404) }
            return Self.response(#"{"resultCount":1,"results":[{"version":"1.1","trackId":6835101484}]}"#, url: request.url!)
        }
        let outcome = await checker.check()
        guard case .decided(let requirement?) = outcome else { return XCTFail("expected an update requirement, got \(outcome)") }
        XCTAssertEqual(requirement.requiredVersion, "1.1")
    }

    private static func response(_ body: String, url: URL, status: Int = 200) -> (Data, URLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
    }
}
