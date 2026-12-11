import AVFoundation
import SwiftUI
import VisionKit

struct DesktopQRScannerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var cameraReady = false
    @State private var cameraMessage: String?
    @State private var scanToken: String?
    @State private var details: AccountDataService.DesktopQRDetails?
    @State private var approving = false

    var body: some View {
        NavigationStack {
            Group {
                if let details {
                    VStack(spacing: 20) {
                        Text(L10n.text("核对 Desktop 上显示的验证码"))
                            .multilineTextAlignment(.center)
                        Text(details.code)
                            .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                        if details.canApprove == false, let provider = details.providerName {
                            Text(L10n.text("请先用 \(provider) 登录 Covey"))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        Button(L10n.text("确认")) { Task { await approve() } }
                            .buttonStyle(InkButtonStyle())
                            .disabled(approving || !model.canUseAccount || details.canApprove == false)
                            .accessibilityIdentifier("desktop-qr-approve")
                    }
                    .padding(24)
                    .frame(maxWidth: 420)
                } else if scanToken != nil {
                    ProgressView()
                } else if let cameraMessage {
                    ContentUnavailableView {
                        Label(cameraMessage, systemImage: "qrcode.viewfinder")
                    }
                } else if cameraReady {
                    DesktopQRReader(onToken: { scanToken = $0 }, onFailure: {
                        cameraMessage = L10n.text("当前设备没有可用相机。")
                    })
                    .safeAreaInset(edge: .bottom) {
                        Text(L10n.text("用相机扫描 Desktop 登录二维码"))
                            .multilineTextAlignment(.center)
                            .padding()
                            .frame(maxWidth: .infinity)
                            .background(.regularMaterial)
                    }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(L10n.text("扫码登录"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(L10n.text("关闭"))
                }
            }
        }
        .task {
            guard DataScannerViewController.isSupported else {
                cameraMessage = L10n.text("当前设备没有可用相机。")
                return
            }
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled else { return }
            if allowed, DataScannerViewController.isAvailable { cameraReady = true }
            else { cameraMessage = L10n.text("请在系统设置中允许 Covey 使用相机后重试。") }
        }
        .task(id: scanToken) {
            guard let scanToken else { return }
            let identity = model.identityGeneration
            do {
                let result = try await model.accountDataService().inspectDesktopQR(scanToken)
                guard !Task.isCancelled, model.identityGeneration == identity, self.scanToken == scanToken else { return }
                details = result
            } catch {
                guard !Task.isCancelled, model.identityGeneration == identity else { return }
                self.scanToken = nil
                model.show(error)
            }
        }
        .onChange(of: model.identityGeneration) { _, _ in dismiss() }
    }

    private func approve() async {
        guard let scanToken, !approving, model.canUseAccount else { return }
        let identity = model.identityGeneration
        approving = true
        defer { approving = false }
        do {
            try await model.accountDataService().approveDesktopQR(scanToken)
            guard model.identityGeneration == identity else { return }
            dismiss()
            model.banner = L10n.text("已允许 Desktop 登录")
        } catch {
            if model.identityGeneration == identity { model.show(error) }
        }
    }
}

private struct DesktopQRReader: UIViewControllerRepresentable {
    let onToken: (String) -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onToken: onToken, onFailure: onFailure) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced, recognizesMultipleItems: false, isHighlightingEnabled: true
        )
        controller.delegate = context.coordinator
        Task { @MainActor [weak controller, weak coordinator = context.coordinator] in
            guard let controller, let coordinator, coordinator.active else { return }
            do { try controller.startScanning() } catch { coordinator.onFailure() }
        }
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        coordinator.active = false
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var active = true
        let onToken: (String) -> Void
        let onFailure: () -> Void

        init(onToken: @escaping (String) -> Void, onFailure: @escaping () -> Void) {
            self.onToken = onToken
            self.onFailure = onFailure
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            let prefix = "tora://desktop-login/"
            for item in addedItems {
                guard active, case .barcode(let barcode) = item,
                      let payload = barcode.payloadStringValue, payload.hasPrefix(prefix) else { continue }
                let token = String(payload.dropFirst(prefix.count))
                guard token.utf8.count == 64, token.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { continue }
                active = false
                scanner.stopScanning()
                onToken(token)
                return
            }
        }
    }
}
