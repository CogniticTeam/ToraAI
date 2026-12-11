// In-app passkeys for Covey on macOS.
//
// A small Node-API addon around AuthenticationServices. The system shows its own passkey sheet
// (Touch ID, iCloud Keychain, phone, security key) attached to the Covey window. The app must be
// signed with the Developer ID provisioning profile and the associated-domains entitlement
// "webcredentials:cogniticteam.com", and cogniticteam.com must list the app in its
// apple-app-site-association file; otherwise the request fails and Covey uses the browser.
//
// JS API (main process only):
//   register(windowHandle, {rpId, challenge, userId, userName, userVerification, exclude[]}) → Promise
//   authenticate(windowHandle, {rpId, challenge, allow[], userVerification}) → Promise
// Byte fields are Buffers both ways. Errors reject with {code: 'canceled'|'failed', ...}.
#import <AppKit/AppKit.h>
#import <AuthenticationServices/AuthenticationServices.h>
#include <node_api.h>
#include <string>

struct Outcome {
	bool ok = false;
	bool registration = false;
	std::string error;  // canceled | failed
	std::string message;
	long nativeCode = 0;
	NSData *credentialID = nil, *clientDataJSON = nil, *attestationObject = nil, *authenticatorData = nil, *signature = nil, *userID = nil;
	napi_deferred deferred = nullptr;
	napi_threadsafe_function tsfn = nullptr;
};

@interface CoveyPasskeyRequest : NSObject <ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding>
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) ASAuthorizationController *controller;
@property(nonatomic, assign) Outcome *outcome;
@end

static NSMutableSet<CoveyPasskeyRequest *> *liveRequests;

@implementation CoveyPasskeyRequest
- (ASPresentationAnchor)presentationAnchorForAuthorizationController:(ASAuthorizationController *)controller {
	return self.window ?: NSApp.keyWindow ?: NSApp.mainWindow;
}
- (void)finish {
	Outcome *outcome = self.outcome;
	self.outcome = nullptr;
	if (outcome) {
		napi_call_threadsafe_function(outcome->tsfn, outcome, napi_tsfn_blocking);
	}
	self.controller = nil;
	[liveRequests removeObject:self];
}
- (void)authorizationController:(ASAuthorizationController *)controller didCompleteWithAuthorization:(ASAuthorization *)authorization {
	Outcome *outcome = self.outcome;
	if (!outcome) return;
	id credential = authorization.credential;
	if ([credential isKindOfClass:[ASAuthorizationPlatformPublicKeyCredentialRegistration class]]) {
		ASAuthorizationPlatformPublicKeyCredentialRegistration *reg = credential;
		outcome->ok = reg.rawAttestationObject != nil;
		outcome->credentialID = reg.credentialID;
		outcome->clientDataJSON = reg.rawClientDataJSON;
		outcome->attestationObject = reg.rawAttestationObject;
		if (!outcome->ok) { outcome->error = "failed"; outcome->message = "missing attestation object"; }
	} else if ([credential isKindOfClass:[ASAuthorizationPlatformPublicKeyCredentialAssertion class]]) {
		ASAuthorizationPlatformPublicKeyCredentialAssertion *assertion = credential;
		outcome->ok = true;
		outcome->credentialID = assertion.credentialID;
		outcome->clientDataJSON = assertion.rawClientDataJSON;
		outcome->authenticatorData = assertion.rawAuthenticatorData;
		outcome->signature = assertion.signature;
		outcome->userID = assertion.userID;
	} else {
		outcome->error = "failed";
		outcome->message = "unsupported credential type";
	}
	[self finish];
}
- (void)authorizationController:(ASAuthorizationController *)controller didCompleteWithError:(NSError *)error {
	Outcome *outcome = self.outcome;
	if (!outcome) return;
	outcome->ok = false;
	outcome->nativeCode = error.code;
	outcome->error = [error.domain isEqualToString:ASAuthorizationErrorDomain] && error.code == ASAuthorizationErrorCanceled ? "canceled" : "failed";
	outcome->message = error.localizedDescription.UTF8String ?: "";
	[self finish];
}
@end

// ---- Node-API helpers ----

#define CHECK(call) do { if ((call) != napi_ok) { napi_throw_error(env, nullptr, "covey-passkeys: " #call); return nullptr; } } while (0)

static bool readString(napi_env env, napi_value object, const char *key, NSString **out) {
	napi_value value; napi_valuetype type;
	if (napi_get_named_property(env, object, key, &value) != napi_ok || napi_typeof(env, value, &type) != napi_ok || type != napi_string) return false;
	size_t length = 0;
	napi_get_value_string_utf8(env, value, nullptr, 0, &length);
	std::string text(length, '\0');
	napi_get_value_string_utf8(env, value, text.data(), length + 1, &length);
	*out = [NSString stringWithUTF8String:text.c_str()];
	return *out != nil;
}

static NSData *bufferData(napi_env env, napi_value value) {
	bool isBuffer = false;
	if (napi_is_buffer(env, value, &isBuffer) != napi_ok || !isBuffer) return nil;
	void *data = nullptr; size_t length = 0;
	napi_get_buffer_info(env, value, &data, &length);
	return [NSData dataWithBytes:data length:length];
}

static NSData *readBuffer(napi_env env, napi_value object, const char *key) {
	napi_value value;
	if (napi_get_named_property(env, object, key, &value) != napi_ok) return nil;
	return bufferData(env, value);
}

static NSArray<NSData *> *readBufferList(napi_env env, napi_value object, const char *key) {
	NSMutableArray<NSData *> *list = [NSMutableArray array];
	napi_value value; bool isArray = false; uint32_t length = 0;
	if (napi_get_named_property(env, object, key, &value) != napi_ok || napi_is_array(env, value, &isArray) != napi_ok || !isArray) return list;
	napi_get_array_length(env, value, &length);
	for (uint32_t i = 0; i < length && i < 64; i++) {
		napi_value item;
		if (napi_get_element(env, value, i, &item) != napi_ok) continue;
		NSData *data = bufferData(env, item);
		if (data.length) [list addObject:data];
	}
	return list;
}

static void putBuffer(napi_env env, napi_value object, const char *key, NSData *data) {
	if (!data) return;
	napi_value buffer; void *copy = nullptr;
	if (napi_create_buffer_copy(env, data.length, data.bytes, &copy, &buffer) == napi_ok) napi_set_named_property(env, object, key, buffer);
}

static void putString(napi_env env, napi_value object, const char *key, const std::string &text) {
	napi_value value;
	if (napi_create_string_utf8(env, text.c_str(), text.size(), &value) == napi_ok) napi_set_named_property(env, object, key, value);
}

// Runs on the JS thread once the system sheet is done.
static void settle(napi_env env, napi_value, void *, void *data) {
	Outcome *outcome = static_cast<Outcome *>(data);
	if (env) {
		napi_value result;
		napi_create_object(env, &result);
		if (outcome->ok) {
			putBuffer(env, result, "credentialId", outcome->credentialID);
			putBuffer(env, result, "clientDataJSON", outcome->clientDataJSON);
			putBuffer(env, result, "attestationObject", outcome->attestationObject);
			putBuffer(env, result, "authenticatorData", outcome->authenticatorData);
			putBuffer(env, result, "signature", outcome->signature);
			putBuffer(env, result, "userHandle", outcome->userID);
			napi_resolve_deferred(env, outcome->deferred, result);
		} else {
			putString(env, result, "code", outcome->error);
			putString(env, result, "message", outcome->message);
			napi_value nativeCode;
			napi_create_int64(env, outcome->nativeCode, &nativeCode);
			napi_set_named_property(env, result, "nativeCode", nativeCode);
			napi_reject_deferred(env, outcome->deferred, result);
		}
	}
	napi_release_threadsafe_function(outcome->tsfn, napi_tsfn_release);
	delete outcome;
}

static NSWindow *windowFromHandle(napi_env env, napi_value handle) {
	NSData *data = bufferData(env, handle);
	if (data.length != sizeof(void *)) return nil;
	void *pointer = nullptr;
	memcpy(&pointer, data.bytes, sizeof(void *));
	NSView *view = (__bridge NSView *)pointer;
	return [view isKindOfClass:[NSView class]] ? view.window : nil;
}

static napi_value start(napi_env env, napi_callback_info info, bool registration) {
	size_t argc = 2; napi_value argv[2];
	CHECK(napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr));
	if (argc < 2) { napi_throw_type_error(env, nullptr, "expected (windowHandle, options)"); return nullptr; }

	NSString *rpId = nil, *userVerification = nil;
	NSData *challenge = readBuffer(env, argv[1], "challenge");
	if (!readString(env, argv[1], "rpId", &rpId) || challenge.length < 16) { napi_throw_type_error(env, nullptr, "rpId and challenge are required"); return nullptr; }
	if (!readString(env, argv[1], "userVerification", &userVerification)) userVerification = ASAuthorizationPublicKeyCredentialUserVerificationPreferenceRequired;

	ASAuthorizationPlatformPublicKeyCredentialProvider *provider = [[ASAuthorizationPlatformPublicKeyCredentialProvider alloc] initWithRelyingPartyIdentifier:rpId];
	ASAuthorizationRequest *request = nil;
	if (registration) {
		NSString *userName = nil;
		NSData *userId = readBuffer(env, argv[1], "userId");
		if (!readString(env, argv[1], "userName", &userName) || !userId.length) { napi_throw_type_error(env, nullptr, "userId and userName are required"); return nullptr; }
		ASAuthorizationPlatformPublicKeyCredentialRegistrationRequest *reg = [provider createCredentialRegistrationRequestWithChallenge:challenge name:userName userID:userId];
		reg.userVerificationPreference = userVerification;
		reg.attestationPreference = ASAuthorizationPublicKeyCredentialAttestationKindNone;
		if (@available(macOS 14.4, *)) {
			NSMutableArray<ASAuthorizationPlatformPublicKeyCredentialDescriptor *> *exclude = [NSMutableArray array];
			for (NSData *id in readBufferList(env, argv[1], "exclude")) [exclude addObject:[[ASAuthorizationPlatformPublicKeyCredentialDescriptor alloc] initWithCredentialID:id]];
			reg.excludedCredentials = exclude;
		}
		request = reg;
	} else {
		ASAuthorizationPlatformPublicKeyCredentialAssertionRequest *assertion = [provider createCredentialAssertionRequestWithChallenge:challenge];
		assertion.userVerificationPreference = userVerification;
		NSMutableArray<ASAuthorizationPlatformPublicKeyCredentialDescriptor *> *allow = [NSMutableArray array];
		for (NSData *id in readBufferList(env, argv[1], "allow")) [allow addObject:[[ASAuthorizationPlatformPublicKeyCredentialDescriptor alloc] initWithCredentialID:id]];
		assertion.allowedCredentials = allow;
		request = assertion;
	}

	Outcome *outcome = new Outcome();
	outcome->registration = registration;
	napi_value promise, name;
	CHECK(napi_create_promise(env, &outcome->deferred, &promise));
	CHECK(napi_create_string_utf8(env, "covey-passkey", NAPI_AUTO_LENGTH, &name));
	CHECK(napi_create_threadsafe_function(env, nullptr, nullptr, name, 0, 1, nullptr, nullptr, nullptr, settle, &outcome->tsfn));

	CoveyPasskeyRequest *pending = [[CoveyPasskeyRequest alloc] init];
	pending.window = windowFromHandle(env, argv[0]);
	pending.outcome = outcome;
	pending.controller = [[ASAuthorizationController alloc] initWithAuthorizationRequests:@[request]];
	pending.controller.delegate = pending;
	pending.controller.presentationContextProvider = pending;
	if (!liveRequests) liveRequests = [NSMutableSet set];
	[liveRequests addObject:pending];
	[pending.controller performRequests];
	return promise;
}

static napi_value Register(napi_env env, napi_callback_info info) { return start(env, info, true); }
static napi_value Authenticate(napi_env env, napi_callback_info info) { return start(env, info, false); }

NAPI_MODULE_INIT() {
	napi_value fn;
	napi_create_function(env, "register", NAPI_AUTO_LENGTH, Register, nullptr, &fn);
	napi_set_named_property(env, exports, "register", fn);
	napi_create_function(env, "authenticate", NAPI_AUTO_LENGTH, Authenticate, nullptr, &fn);
	napi_set_named_property(env, exports, "authenticate", fn);
	return exports;
}
