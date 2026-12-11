import Foundation
import XCTest
@testable import CoveyChatCore

final class AuthFailureMessageTests: XCTestCase {
    func testMissingGoogleRouteIsReportedAsGoogleUnavailable() async throws {
        TestURLProtocol.install { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertTrue(["/auth/google/challenge", "/auth/google/login"].contains(request.url?.path ?? ""))
            return try .json(["detail": "Not found"], status: 404)
        }
        let service = AuthService(baseURL: URL(string: "https://auth.fixture.invalid")!, client: TestURLProtocol.client())

        do {
            _ = try await service.googleChallenge()
            XCTFail("A missing route cannot start Google authorization")
        } catch {
            XCTAssertEqual(AuthService.errorMessage(for: error), L10n.text("Google 登录暂不可用，请稍后重试。"))
        }
        do {
            _ = try await service.googleSignIn(identityToken: "fixture-proof", challengeID: "fixture-challenge")
            XCTFail("A missing route cannot sign in a Google account")
        } catch {
            XCTAssertEqual(AuthService.errorMessage(for: error), L10n.text("Google 登录暂不可用，请稍后重试。"))
        }
    }

    func testLegacyCaptchaErrorExplainsTheServerMismatchNotAnAccountBan() {
        let failure = ChatError.http(403, nil, "人机验证失败，请重试")
        let message = AuthService.errorMessage(for: failure)
        XCTAssertTrue(message.contains("服务端"))
        XCTAssertTrue(message.contains("人机验证"))
        XCTAssertTrue(message.contains("不代表账号被停用"))
        XCTAssertFalse(message.contains("更换账号"))
    }

    func testStructuredCaptchaCodesUseTheSameContractMessage() {
        for code in ["human_verification_failed", "human_verification_required", "captcha_required", "TURNSTILE_REQUIRED"] {
            let message = AuthService.errorMessage(for: ChatError.http(403, code, "Forbidden"))
            XCTAssertTrue(message.contains("更新服务端"), code)
            XCTAssertFalse(message.contains("更换账号"), code)
        }
    }

    func testResetProofFailureStillRequestsARealSecurityVerification() {
        let failure = ChatError.http(403, "human_verification_failed", "人机验证失败")
        let message = AuthService.errorMessage(for: failure, passwordReset: true)
        XCTAssertTrue(message.contains("重新完成验证"))
        XCTAssertFalse(message.contains("更新服务端"))
        XCTAssertFalse(message.contains("更换账号"))
    }

    func testUnknownForbiddenDoesNotAssertAnAccountStateOrEchoSensitiveDetails() {
        let message = AuthService.errorMessage(for: ChatError.http(403, nil, "private-fixture-password-and-account"))
        XCTAssertTrue(message.contains("HTTP 403"))
        XCTAssertFalse(message.contains("private-fixture"))
        XCTAssertFalse(message.contains("账号已被停用"))
        XCTAssertFalse(message.contains("更换账号"))
    }

    func testExplicitAccountRestrictionsAreNotBypassedOrMislabeled() {
        for code in ["ACCOUNT_BANNED", "account_disabled", "account_suspended"] {
            let message = AuthService.errorMessage(for: ChatError.http(403, code, "Forbidden"))
            XCTAssertTrue(message.contains("账号已被停用"), code)
            XCTAssertFalse(message.contains("更新服务端"), code)
        }
    }

    func testGatewayChallengeIsNotReportedAsABannedAccount() {
        let message = AuthService.errorMessage(for: ChatError.http(403, "gateway_challenge", "Forbidden"))
        XCTAssertTrue(message.contains("网关拦截"))
        XCTAssertTrue(message.contains("不代表账号被停用"))
    }

    func testWrongCredentialsRateLimitsAndServerOutagesRemainDistinct() {
        XCTAssertTrue(AuthService.errorMessage(for: ChatError.http(401, nil, "wrong")).contains("账号、密码或验证码无效"))
        XCTAssertTrue(AuthService.errorMessage(for: ChatError.http(429, nil, "locked")).contains("过于频繁"))
        let unavailable = AuthService.errorMessage(for: ChatError.http(503, "ACCOUNT_BANNED", "upstream failed"))
        XCTAssertTrue(unavailable.contains("服务暂时不可用"))
        XCTAssertFalse(unavailable.contains("账号已被停用"))
    }

    func testRealLoginPathKeepsCaptchaRemovedAndDoesNotAcceptAForbiddenSession() async throws {
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/auth/login")
            let body = try fixtureRequestBody(request)
            XCTAssertNil(body["cf-turnstile-response"])
            return try .json(["detail": "人机验证失败，请重试"], status: 403)
        }
        let service = AuthService(baseURL: URL(string: "https://auth.fixture.invalid")!, client: TestURLProtocol.client())
        do {
            _ = try await service.signIn(account: "person@fixture.invalid", password: "fixture-password")
            XCTFail("A server rejection must not create a session")
        } catch {
            XCTAssertTrue(AuthService.errorMessage(for: error).contains("更新服务端"))
        }
        XCTAssertEqual(TestURLProtocol.requests.count, 1)
        XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.path == "/auth/me" })
    }

    func testActualGatewayHeaderIsPreservedByHTTPClient() async throws {
        TestURLProtocol.install { _ in
            HTTPFixture(status: 403, headers: ["Content-Type": "text/html", "cf-mitigated": "challenge"], chunks: [Data("<html>Gateway</html>".utf8)])
        }
        let service = AuthService(baseURL: URL(string: "https://auth.fixture.invalid")!, client: TestURLProtocol.client())
        do {
            _ = try await service.signIn(account: "person@fixture.invalid", password: "fixture-password")
            XCTFail("A gateway challenge must not create a session")
        } catch {
            guard let failure = error as? ChatError, case .http(403, "gateway_challenge", _) = failure else {
                return XCTFail("Lost gateway classification")
            }
            XCTAssertTrue(AuthService.errorMessage(for: error).contains("网关拦截"))
        }
    }

    func testExplicitServerCodeTakesPrecedenceOverAnExtraGatewayHeader() async throws {
        TestURLProtocol.install { _ in
            var response = try HTTPFixture.json(["code": "ACCOUNT_BANNED", "detail": "Forbidden"], status: 403)
            response.headers["cf-mitigated"] = "challenge"
            return response
        }
        let service = AuthService(baseURL: URL(string: "https://auth.fixture.invalid")!, client: TestURLProtocol.client())
        do {
            _ = try await service.signIn(account: "person@fixture.invalid", password: "fixture-password")
            XCTFail("An account restriction must remain rejected")
        } catch {
            XCTAssertTrue(AuthService.errorMessage(for: error).contains("账号已被停用"))
        }
    }
}
