import StoreKit
import SwiftUI

struct SubscriptionQuotaView: View {
    @EnvironmentObject private var model: AppModel
    /// Opened from a deep link: show the plans straight away, with this page underneath to go back to.
    @State private var showsOffers: Bool

    init(opensOffers: Bool = false) {
        _showsOffers = State(initialValue: opensOffers)
    }

    var body: some View {
        SubscriptionQuotaContent(owner: model.owner)
            .id(model.owner + "|" + String(model.canUseAccount))
            .navigationTitle(L10n.text("订阅与额度"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showsOffers) { SubscriptionOffersView() }
    }
}

private struct SubscriptionQuotaContent: View {
    let owner: String
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = AppStoreSubscriptions.shared
    @State private var quota: AccountQuotaOverview?
    @State private var loading = false
    @State private var loadFailed = false
    @State private var selectedCard: AccountQuotaOverview.Card?
    @State private var resetting = false
    @State private var resetFeedback: String?

    var body: some View {
        SettingsPage {
            SettingsGroup(L10n.text("当前套餐")) {
                if let quota, model.canUseAccount {
                    SettingsRow(icon: "creditcard", title: SubscriptionOffer.name(for: quota.subscription), showsChevron: false)
                        .accessibilityIdentifier("account-subscription-plan")
                    if let expiresAt = date(from: quota.subscription?.expiresAt) {
                        SettingsDivider()
                        SettingsRow(icon: "calendar",
                                    title: quota.subscription?.isPromotion == true ? L10n.text("免费使用至") : L10n.text("订阅到期"),
                                    value: dateLabel(expiresAt), showsChevron: false)
                    }
                    if quota.subscription?.isPromotion == true {
                        SettingsDivider()
                        notice(L10n.text("节日期间所有用户可免费使用 Pro 权益，结束后自动恢复原有套餐。"))
                            .accessibilityIdentifier("account-subscription-promotion")
                    }
                    SettingsDivider()
                }
                if model.canUseAccount, let plan = store.sandboxPlan(for: owner) {
                    notice(L10n.text("沙盒套餐 \(plan) 已验证"))
                    SettingsDivider()
                }
                NavigationLink { SubscriptionOffersView(currentPlanID: quota?.subscription.flatMap { $0.isPromotion ? nil : $0.planId }) } label: {
                    SettingsRow(icon: "list.bullet.rectangle", title: L10n.text("查看套餐"))
                }
                .accessibilityIdentifier("account-subscription-offers")
            }

            if model.canUseAccount {
                usageGroup
                if let quota {
                    resetCardsGroup(quota)
                    if !quota.history.isEmpty { resetHistory(quota.history) }
                }
            } else {
                SettingsGroup {
                    Button { CoveyHaptics.tap(); model.sheet = .login } label: {
                        SettingsRow(icon: "person.crop.circle", title: L10n.text("登录 Covey"))
                    }
                    .disabled(model.isSigningOut)
                }
            }
        }
        .task {
            await reload()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                await reload(reportError: false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppStoreSubscriptions.changed)) { event in
            guard event.object as? String == owner else { return }
            Task { await reload() }
        }
        .refreshable { if !resetting { await reload() } }
        .toolbar {
            if model.canUseAccount {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await reload() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(L10n.text("刷新"))
                    .accessibilityIdentifier("account-quota-refresh")
                    .disabled(loading || resetting)
                }
            }
        }
        .confirmationDialog(
            L10n.text("使用重置卡"),
            isPresented: Binding(get: { selectedCard != nil }, set: { if !$0 { selectedCard = nil } }),
            titleVisibility: .visible, presenting: selectedCard
        ) { card in
            Button(L10n.text("确认使用")) {
                Task { await reset(with: card) }
            }
        } message: { _ in
            Text(L10n.text("使用后将消耗一张重置卡，工作额度立即恢复。"))
        }
    }

    private var usageGroup: some View {
        SettingsGroup(L10n.text("工作额度"), footer: L10n.text("网页版和 Desktop 的官方工作共用账号额度。普通聊天不扣额度。")) {
            if let quota {
                if quota.workWindows.isEmpty {
                    notice(quota.hasWorkAccess ? L10n.text("当前套餐暂无工作额度。") :
                           L10n.text("Pro 或更高档位可使用官方工作模型。"))
                }
                ForEach(quota.workWindows) { window in
                    quotaWindow(window)
                    if window.id != quota.workWindows.last?.id { SettingsDivider() }
                }
            } else if !loadFailed {
                ProgressView().frame(maxWidth: .infinity).padding(18)
            }
        }
    }

    private func quotaWindow(_ window: AccountQuotaOverview.Window) -> some View {
        let progress = min(100, max(0, window.remainingPercent)) / 100
        let percent = progress.formatted(.percent.precision(.fractionLength(0)).locale(L10n.locale))
        return VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                Text(percent).foregroundStyle(CoveyColor.settingsSecondary).monospacedDigit()
            } label: {
                Text(windowTitle(window.key)).font(.body.weight(.medium))
            }
            ProgressView(value: progress)
                .accessibilityLabel(windowTitle(window.key))
                .accessibilityValue(percent)
            if let available = window.availableCredits, let limit = window.limitCredits {
                Text(L10n.text("可用 \(credits(available)) / \(credits(limit)) Credits"))
                    .font(.footnote).foregroundStyle(CoveyColor.settingsSecondary)
            }
            if let resetAt = date(from: window.resetAt) {
                Text(L10n.text("下次额度释放 \(dateLabel(resetAt))"))
                    .font(.footnote).foregroundStyle(CoveyColor.settingsSecondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("account-quota-window-" + window.key)
    }

    private func resetCardsGroup(_ quota: AccountQuotaOverview) -> some View {
        let available = quota.cards.filter { $0.status == "available" }
        return SettingsGroup(L10n.text("额度重置卡")) {
            if let resetFeedback { notice(resetFeedback) }
            if available.isEmpty { notice(L10n.text("暂无可用重置卡")) }
            ForEach(available) { card in
                let expiresAt = Date(timeIntervalSince1970: card.expires_at / 1000)
                let day = expiresAt.formatted(.dateTime.month().day().locale(L10n.locale))
                Button {
                    CoveyHaptics.tap()
                    selectedCard = card
                } label: {
                    SettingsRow(icon: "arrow.counterclockwise", title: L10n.text("使用重置卡"),
                                value: L10n.text("\(day) 到期"))
                }
                .accessibilityValue(L10n.text("\(dateLabel(expiresAt)) 到期"))
                .accessibilityIdentifier("account-quota-reset-card")
                .disabled(quota.workWindows.isEmpty || resetting || loading || loadFailed)
                if card.id != available.last?.id { SettingsDivider() }
            }
        }
    }

    private func resetHistory(_ resets: [AccountQuotaOverview.Reset]) -> some View {
        SettingsGroup(L10n.text("重置记录")) {
            ForEach(resets) { reset in
                SettingsRow(icon: "clock.arrow.circlepath",
                            title: reset.card_id == nil ? L10n.text("管理员重置") : L10n.text("已使用重置卡"),
                            value: dateLabel(Date(timeIntervalSince1970: reset.created_at / 1000)), showsChevron: false)
                if reset.id != resets.last?.id { SettingsDivider() }
            }
        }
        .accessibilityIdentifier("account-quota-reset-history")
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(.footnote).foregroundStyle(CoveyColor.settingsSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
    }

    private func reload(reportError: Bool = true) async {
        guard model.canUseAccount, owner == model.owner, !loading else { return }
        loading = true
        loadFailed = false
        defer { loading = false }
        do {
            let snapshot = try await model.accountDataService().quota()
            guard !Task.isCancelled, owner == model.owner, model.canUseAccount else { return }
            quota = snapshot
        } catch {
            guard !Task.isCancelled, owner == model.owner, model.canUseAccount else { return }
            loadFailed = true
            if reportError { model.show(error) { Task { await reload() } } }
        }
    }

    private func reset(with card: AccountQuotaOverview.Card) async {
        guard !resetting, !loading, model.canUseAccount, owner == model.owner else { return }
        resetting = true
        resetFeedback = nil
        defer { resetting = false }
        do {
            try await model.accountDataService().useQuotaResetCard(card.id)
            guard owner == model.owner, model.canUseAccount else { return }
            resetFeedback = L10n.text("额度已重置")
        } catch {
            guard owner == model.owner, model.canUseAccount else { return }
            model.show(error)
        }
        await reload()
    }
}

struct SubscriptionOffersView: View {
    private enum BillingCycle: CaseIterable {
        case monthly, yearly

        var name: String {
            switch self {
            case .monthly: L10n.text("月付")
            case .yearly: L10n.text("年付")
            }
        }

        func productID(for offer: SubscriptionOffer) -> String? {
            self == .yearly ? offer.yearlyProductID : offer.monthlyProductID
        }

        func label(for price: String) -> String {
            self == .yearly ? L10n.text("\(price) / 年") : L10n.text("\(price) / 月")
        }
    }

    let currentPlanID: String?
    let playsCelebrationEffects: Bool
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var store = AppStoreSubscriptions.shared
    @Namespace private var planSelection
    @State private var selectedPlanID: String
    @State private var cycle: BillingCycle = .monthly
    @State private var managesSubscriptions = false
    @State private var feedback: String?
    @State private var activation: SubscriptionActivation?
    @State private var returnToQuota = false

    private static let paidOffers = SubscriptionOffer.catalog.filter {
        $0.monthlyProductID != nil || $0.yearlyProductID != nil
    }

    private let contentWidth: CGFloat = 820

    init(currentPlanID: String? = nil, playsCelebrationEffects: Bool = true) {
        self.currentPlanID = currentPlanID
        self.playsCelebrationEffects = playsCelebrationEffects
        let currentOffer = Self.paidOffers.first { $0.id == currentPlanID }
        _selectedPlanID = State(initialValue: currentOffer?.id ?? "pro")
    }

    private var selectedOffer: SubscriptionOffer? {
        Self.paidOffers.first { $0.id == selectedPlanID } ?? Self.paidOffers.first
    }

    private var violet: Color {
        colorScheme == .dark
            ? Color(red: 0.79, green: 0.70, blue: 1)
            : Color(red: 0.32, green: 0.23, blue: 0.54)
    }

    var body: some View {
        GeometryReader { viewport in
            let width = min(contentWidth, max(0, viewport.size.width - 40))
            let usesColumns = width >= 640 && !dynamicTypeSize.isAccessibilitySize
            let inlineCheckout = viewport.size.height < 390 || dynamicTypeSize.isAccessibilitySize
            VStack(spacing: 0) {
                if let offer = selectedOffer {
                    let selectedCycle: BillingCycle = offer.monthlyProductID == nil ? .yearly : cycle
                    let product = product(for: offer, cycle: selectedCycle)
                    planPicker.frame(maxWidth: width)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            planDetails(offer, cycle: selectedCycle, width: width, usesColumns: usesColumns)
                            accountActions
                            if inlineCheckout { checkout(offer, cycle: selectedCycle, product: product) }
                        }
                        .padding(.top, 10)
                        .padding(.bottom, 16)
                        .frame(width: width, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                    .id(offer.id)
                    .defaultScrollAnchor(.top, for: .initialOffset)
                    .scrollBounceBehavior(.basedOnSize)
                    .refreshable { await loadProducts() }
                    .accessibilityIdentifier("subscription-offers-scroll")
                    if !inlineCheckout {
                        checkout(offer, cycle: selectedCycle, product: product)
                            .padding(.top, 10)
                            .padding(.bottom, 8)
                            .frame(maxWidth: width)
                    }
                } else {
                    Color.clear.task { model.showError() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .foregroundStyle(CoveyColor.ink)
        .tint(CoveyColor.ink)
        .background(CoveyColor.settingsBackground.ignoresSafeArea())
        .navigationTitle(L10n.text("查看套餐"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                }
                .accessibilityLabel(L10n.text("关闭"))
                .accessibilityIdentifier("subscription-offers-close")
            }
        }
        .manageSubscriptionsSheet(isPresented: $managesSubscriptions)
        .task { await loadProducts() }
        .onChange(of: model.owner) { _, _ in
            feedback = nil
            activation = nil
            returnToQuota = false
            selectedPlanID = "pro"
            cycle = .monthly
        }
        .onReceive(NotificationCenter.default.publisher(for: AppStoreSubscriptions.activated)) { event in
            guard let success = event.object as? SubscriptionActivation, success.owner == model.owner else { return }
            activation = success
        }
        .fullScreenCover(item: $activation, onDismiss: {
            if returnToQuota { returnToQuota = false; dismiss() }
        }) { success in
            SubscriptionCelebrationView(planName: success.planName, playsEffects: playsCelebrationEffects) {
                activation = nil
            } onViewQuota: {
                returnToQuota = true
                activation = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppStoreSubscriptions.changed)) { event in
            if event.object as? String == model.owner {
                feedback = L10n.text("订阅已同步到 Covey 账号")
            }
        }
    }

    private var planPicker: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(Self.paidOffers) { offer in
                        let selected = offer.id == selectedOffer?.id
                        Button {
                            guard !selected else { return }
                            CoveyHaptics.selection()
                            cycle = .monthly
                            selectedPlanID = offer.id
                        } label: {
                            Text(offer.name)
                                .font(.subheadline.weight(selected ? .semibold : .medium))
                                .fixedSize()
                                .padding(.horizontal, 12)
                                .frame(minWidth: 44, minHeight: 44)
                                .foregroundStyle(selected ? CoveyColor.accentForeground : CoveyColor.ink)
                                .background {
                                    if selected {
                                        Capsule()
                                            .fill(CoveyColor.ink)
                                            .matchedGeometryEffect(id: "selected-plan", in: planSelection)
                                    }
                                }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("subscription-plan-" + offer.id)
                        .id(offer.id)
                    }
                }
                .padding(4)
                .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.1), value: selectedPlanID)
                .glassEffect(.regular.interactive(), in: Capsule())
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.center, for: .alignment)
            .accessibilityIdentifier("subscription-plan-picker")
            .onChange(of: selectedPlanID, initial: true) { _, id in
                reader.scrollTo(id, anchor: .center)
            }
        }
        .disabled(store.transactionInProgress)
    }

    private func planDetails(_ offer: SubscriptionOffer, cycle: BillingCycle, width: CGFloat, usesColumns: Bool) -> some View {
        let layout = usesColumns
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 18))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
        return layout {
            VStack(alignment: .leading, spacing: 10) {
                billingOptions(offer, selectedCycle: cycle, stacksCards: usesColumns)
                Text(L10n.text("按所选周期自动续订，可在 App Store 管理或取消。"))
                    .font(.caption)
                    .foregroundStyle(CoveyColor.stone)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: usesColumns ? (width - 18) * 0.40 : nil, alignment: .leading)
            benefits(offer)
        }
    }

    private func benefits(_ offer: SubscriptionOffer) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 13) {
                CoveyMark(size: 23)
                    .foregroundStyle(violet)
                    .frame(width: 44, height: 44)
                    .background(violet.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Covey \(offer.name)")
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("subscription-plan-heading")
                    if currentPlanID == offer.id {
                        Text(L10n.text("当前套餐"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(violet)
                    }
                }
            }
            Divider()
            Text(L10n.text("套餐权益"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(CoveyColor.stone)
                .accessibilityAddTraits(.isHeader)
            if let limits = offer.workLimits {
                benefit("cpu", L10n.text("使用官方工作模型"))
                ForEach(["fiveHour", "week"], id: \.self) { key in
                    if limits[key] != nil {
                        benefit(key == "fiveHour" ? "clock" : "calendar", windowTitle(key))
                    }
                }
                benefit("arrow.left.arrow.right", L10n.text("网页版和 Desktop 共用工作额度"))
            } else {
                benefit("person.crop.circle", L10n.text("订阅状态随 Covey 账号同步"))
            }
            benefit("bubble.left", L10n.text("普通聊天不扣工作额度"))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CoveyColor.settingsCard, in: RoundedRectangle(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(CoveyColor.line.opacity(0.6)).allowsHitTesting(false) }
    }

    private func benefit(_ icon: String, _ title: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(violet)
                .frame(width: 23, height: 22)
                .accessibilityHidden(true)
            Text(title).font(.subheadline)
        }
    }

    private func billingOptions(_ offer: SubscriptionOffer, selectedCycle: BillingCycle, stacksCards: Bool) -> some View {
        let cycles = BillingCycle.allCases.filter { $0.productID(for: offer) != nil }
        let layout = stacksCards || dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            ForEach(cycles, id: \.self) { option in
                let isSelected = selectedCycle == option
                let price = product(for: offer, cycle: option)?.displayPrice
                if cycles.count == 1 {
                    billingCard(option, price: price, isSelected: true, selectable: false)
                } else {
                    Button {
                        guard !isSelected else { return }
                        cycle = option
                        CoveyHaptics.selection()
                    } label: {
                        billingCard(option, price: price, isSelected: isSelected, selectable: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier(option == .monthly ? "subscription-cycle-monthly" : "subscription-cycle-yearly")
                }
            }
        }
        .disabled(store.transactionInProgress)
    }

    private func billingCard(_ option: BillingCycle, price: String?, isSelected: Bool, selectable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(option.name)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if selectable {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? violet : CoveyColor.stone)
                        .accessibilityHidden(true)
                }
            }
            if let price {
                Text(price)
                    .font(.title.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? violet : CoveyColor.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .accessibilityIdentifier(isSelected ? "subscription-selected-price" : "subscription-option-price")
            } else if store.loading {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(L10n.text("正在获取 App Store 价格…"))
            } else {
                Text(verbatim: "—")
                    .font(.title.weight(.medium))
                    .foregroundStyle(CoveyColor.stone)
                    .accessibilityHidden(true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
        .background(CoveyColor.settingsCard, in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(isSelected ? violet : CoveyColor.line, lineWidth: isSelected ? 1.5 : 1)
                .background(isSelected ? violet.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 20))
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: 20))
    }

    private var accountActions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 2))
            : AnyLayout(HStackLayout(spacing: 20))
        return VStack(spacing: 0) {
            layout {
                Button {
                    let owner = model.owner
                    Task { await restore(owner: owner) }
                } label: {
                    Text(L10n.text("恢复购买")).frame(minHeight: 44)
                }
                .accessibilityIdentifier("account-app-store-restore")
                .disabled(!model.canUseAccount || store.transactionInProgress)
                Button { managesSubscriptions = true } label: {
                    Text(L10n.text("App Store 订阅管理")).frame(minHeight: 44)
                }
                .accessibilityIdentifier("account-app-store-subscriptions")
            }
            .foregroundStyle(violet)
            layout {
                Link(destination: SettingsLinks.terms) { Text(L10n.text("服务协议")).frame(minHeight: 44) }
                Link(destination: SettingsLinks.privacy) { Text(L10n.text("隐私政策")).frame(minHeight: 44) }
            }
            .foregroundStyle(CoveyColor.stone)
        }
        .frame(maxWidth: .infinity)
        .font(.footnote.weight(.medium))
        .multilineTextAlignment(.center)
        .buttonStyle(.plain)
    }

    private func checkout(_ offer: SubscriptionOffer, cycle: BillingCycle, product: Product?) -> some View {
        let title = L10n.text("订阅 \(offer.name)")
        let displayedPrice = product.map { cycle.label(for: $0.displayPrice) }
        return VStack(spacing: 8) {
            if let message = feedback {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(CoveyColor.stone)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("app-store-subscription-feedback")
            }
            Button {
                if !model.canUseAccount {
                    model.sheet = .login
                } else if !AppStore.canMakePayments {
                    model.showError()
                } else if let product {
                    let owner = model.owner
                    Task { await purchase(product, owner: owner) }
                } else {
                    feedback = nil
                    // A retry only loads prices. The next tap confirms the priced offer.
                    Task { await loadProducts() }
                }
            } label: {
                VStack(spacing: 2) {
                    Text(title)
                    if let displayedPrice {
                        Text(displayedPrice)
                            .font(.footnote.weight(.medium))
                            .monospacedDigit()
                            .opacity(0.80)
                    }
                }
                .multilineTextAlignment(.center)
            }
            .buttonStyle(InkButtonStyle())
            .disabled(model.isSigningOut || store.transactionInProgress || (model.canUseAccount && store.loading))
            .accessibilityLabel(displayedPrice.map { L10n.text("订阅 \(offer.name) \($0)") } ?? title)
            .accessibilityIdentifier(cycle.productID(for: offer).map { "purchase-" + $0 } ?? "subscription-purchase")
        }
    }

    private func product(for offer: SubscriptionOffer, cycle: BillingCycle) -> Product? {
        cycle.productID(for: offer).flatMap { store.products[$0] }
    }

    private func purchase(_ product: Product, owner: String) async {
        guard owner == model.owner else { return }
        feedback = nil
        do {
            let outcome = try await store.purchase(product, model: model)
            guard owner == model.owner else { return }
            switch outcome {
            case .purchased: feedback = L10n.text("订阅已同步到 Covey 账号")
            case .pending: feedback = L10n.text("购买等待 Apple 确认")
            case .cancelled: break
            case .syncing: feedback = L10n.text("Apple 已确认购买，正在同步套餐")
            case .sandbox(let plan): feedback = L10n.text("沙盒套餐 \(plan) 已验证")
            }
        } catch {
            if owner == model.owner { model.show(error) }
        }
    }

    private func loadProducts() async {
        do {
            try await store.loadProducts()
            if !store.loading, model.canUseAccount, let offer = selectedOffer,
               product(for: offer, cycle: offer.monthlyProductID == nil ? .yearly : cycle) == nil { model.showError() }
        } catch { model.show(error) }
    }

    private func restore(owner: String) async {
        guard owner == model.owner else { return }
        feedback = nil
        do {
            let restored = try await store.restore(model: model)
            guard owner == model.owner else { return }
            if restored.count > 0 { feedback = L10n.text("订阅已同步到 Covey 账号") }
            else if let plan = restored.sandboxPlan { feedback = L10n.text("沙盒套餐 \(plan) 已验证") }
            else { feedback = L10n.text("此 Apple 账户没有可恢复的 Covey 订阅。") }
        } catch StoreKitError.userCancelled {
        } catch is CancellationError {
        } catch {
            if owner == model.owner { model.show(error) }
        }
    }


}

private func windowTitle(_ key: String) -> String {
    switch key {
    case "fiveHour": L10n.text("5 小时滚动额度")
    case "week": L10n.text("7 天滚动额度")
    case "month": L10n.text("30 天滚动额度")
    default: L10n.text("工作额度")
    }
}

private func credits(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...2)).locale(L10n.locale))
}

private func date(from value: String?) -> Date? {
    guard let value else { return nil }
    return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
        ?? (try? Date.ISO8601FormatStyle().parse(value))
}

private func dateLabel(_ date: Date) -> String {
    date.formatted(.dateTime.year().month().day().hour().minute().locale(L10n.locale))
}
