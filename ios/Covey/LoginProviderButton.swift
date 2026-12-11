import SwiftUI
import UIKit

struct LoginProviderButton: UIViewRepresentable {
    static let titlePointSize: CGFloat = 16

    enum Provider: String {
        case google = "Google"
        case apple = "Apple"
        case github = "GitHub"
        case qq = "QQ"

        var imageName: String { rawValue + "LoginMark" }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.layoutDirection) private var layoutDirection
    @ScaledMetric(relativeTo: .body) private var titleSize = LoginProviderButton.titlePointSize
    @ScaledMetric(relativeTo: .body) private var logoSize: CGFloat = 20

    let provider: Provider
    let minimumHeight: CGFloat
    let authorize: (UIWindow) -> Void

    private var ink: UIColor { provider == .apple || colorScheme == .light ? .black : .white }

    func makeCoordinator() -> Coordinator { Coordinator(authorize: authorize) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.contentHorizontalAlignment = .center
        button.tintAdjustmentMode = .normal
        button.addTarget(context.coordinator, action: #selector(Coordinator.press(_:)), for: .touchUpInside)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.authorize = authorize
        let titleColor = ink
        var configuration = UIButton.Configuration.plain()
        configuration.title = L10n.text("通过 \(provider.rawValue) 继续")
        configuration.titleAlignment = .center
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.baseForegroundColor = titleColor
        configuration.image = alignedLogo()
        configuration.imagePadding = 8
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var styled = attributes
            styled.font = UIFont.systemFont(ofSize: titleSize, weight: .medium)
            styled.foregroundColor = titleColor
            return styled
        }
        button.tintColor = titleColor
        button.configuration = configuration
        button.titleLabel?.numberOfLines = 0
        button.semanticContentAttribute = layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        button.accessibilityLabel = configuration.title
        button.accessibilityIdentifier = provider.rawValue.lowercased() + "-sign-in"
        button.isEnabled = isEnabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        let fitting = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(minimumHeight, fitting.height))
    }

    private func alignedLogo() -> UIImage? {
        let asset = provider == .apple ? UIImage(systemName: "apple.logo") : UIImage(named: provider.imageName)
        guard let asset else { return nil }
        let image = provider == .apple || provider == .github
            ? asset.withTintColor(ink, renderingMode: .alwaysOriginal)
            : asset
        let canvas = CGSize(width: logoSize, height: logoSize)
        let scale = logoSize / max(image.size.width, image.size.height)
        let width = image.size.width * scale
        let height = image.size.height * scale
        let rect = CGRect(x: (canvas.width - width) / 2, y: (canvas.height - height) / 2, width: width, height: height)
        return UIGraphicsImageRenderer(size: canvas).image { _ in image.draw(in: rect) }
            .withRenderingMode(.alwaysOriginal)
    }

    @MainActor
    final class Coordinator: NSObject {
        var authorize: (UIWindow) -> Void

        init(authorize: @escaping (UIWindow) -> Void) { self.authorize = authorize }

        @objc func press(_ button: UIButton) {
            guard let window = button.window else { return }
            authorize(window)
        }
    }
}
