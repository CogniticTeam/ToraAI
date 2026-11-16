import SwiftUI
import WebKit

struct VerificationChallengeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appWindowLayout) private var windowLayout
    let purpose: VerificationPurpose
    let onToken: (String) -> Void
    @State private var failure: String?
    @State private var attempt = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("完成安全验证"))
                .font(.title2.weight(.semibold))
            Text(L10n.text("验证由 Cloudflare 提供。完成后继续，验证结果过期时需要重新获取。"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let service = try? model.authenticationService() {
                VerificationWebView(
                    url: service.verificationURL(purpose: purpose, dark: colorScheme == .dark),
                    onToken: onToken,
                    onFailure: { failure = $0 }
                )
                .id(attempt)
                .frame(height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            } else {
                Text(L10n.text("服务地址无效，请先在设置中配置 HTTPS 服务。"))
                    .foregroundStyle(ToraColor.danger)
            }
            if let failure {
                Text(failure)
                    .font(.footnote)
                    .foregroundStyle(ToraColor.danger)
                    .accessibilityLabel(L10n.text("验证失败，\(failure)"))
                Button(L10n.text("重新加载验证")) {
                    ToraHaptics.tap()
                    self.failure = nil
                    attempt = UUID()
                }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
            }
        }
        .padding(.horizontal, CGFloat(windowLayout.verificationInset))
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TrialVerificationView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appWindowLayout) private var windowLayout
    @State private var busy = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var attempt = UUID()

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                VerificationChallengeView(purpose: .trial) { token in
                    guard !busy else { return }
                    busy = true
                    error = nil
                    task = Task {
                        do { try await model.completeVerification(token) }
                        catch {
                            if !Task.isCancelled { self.error = error.localizedDescription }
                        }
                        busy = false
                    }
                }
                .id(attempt)
                .disabled(busy)
                if busy { ProgressView(L10n.text("正在确认验证结果…")) }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(ToraColor.danger).padding(.horizontal, CGFloat(windowLayout.verificationInset))
                    Button(L10n.text("重新验证")) { ToraHaptics.tap(); self.error = nil; attempt = UUID() }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                }
            }
        }
        .navigationTitle(L10n.text("账号验证"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L10n.text("关闭")) { ToraHaptics.tap(); task?.cancel(); dismiss() }
            }
        }
        .onDisappear { task?.cancel() }
    }
}

private struct VerificationWebView: UIViewRepresentable {
    let url: URL
    let onToken: (String) -> Void
    let onFailure: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.userContentController.add(context.coordinator, name: "toraVerification")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "toraVerification")
        uiView.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: VerificationWebView
        private var delivered = false

        init(parent: VerificationWebView) { self.parent = parent }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            let origin = message.frameInfo.securityOrigin
            guard message.name == "toraVerification", message.frameInfo.isMainFrame,
                  origin.protocol == "https", origin.host.lowercased() == parent.url.host?.lowercased(),
                  (origin.port == 0 ? 443 : origin.port) == (parent.url.port ?? 443),
                  let current = message.webView?.url, HTTPClient.sameOrigin(current, parent.url),
                  let body = message.body as? [String: Any], let status = body["status"] as? String else { return }
            if status == "verified" {
                guard !delivered, let token = body["token"] as? String, !token.isEmpty, token.count <= 2048,
                      token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return }
                delivered = true
                parent.onToken(token)
            } else if ["expired", "error", "timeout"].contains(status) {
                delivered = false
                parent.onFailure(status == "expired" ? L10n.text("验证已过期，请重新验证。") : L10n.text("验证未完成，请重新加载或检查网络。"))
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let target = navigationAction.request.url else { decisionHandler(.cancel); return }
            let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            if mainFrame {
                decisionHandler(HTTPClient.sameOrigin(parent.url, target) && target.path == parent.url.path ? .allow : .cancel)
            } else {
                let blank = ["about:blank", "about:srcdoc"].contains(target.absoluteString)
                let challenge = target.scheme == "https" && target.host == "challenges.cloudflare.com"
                decisionHandler(blank || challenge || HTTPClient.sameOrigin(parent.url, target) ? .allow : .cancel)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if navigationResponse.isForMainFrame, let response = navigationResponse.response as? HTTPURLResponse,
               !(200..<300).contains(response.statusCode) {
                parent.onFailure(L10n.text("验证页面无法加载（HTTP \(response.statusCode)）。请确认服务已部署移动验证页面。"))
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { parent.onFailure(L10n.text("无法加载验证，请检查网络后重试。")) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { parent.onFailure(L10n.text("无法安全连接验证服务，请检查 HTTPS 地址和网络。")) }
        }
    }
}
