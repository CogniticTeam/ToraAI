import Foundation
import StoreKit
import SwiftUI

struct SubscriptionOffer: Decodable, Identifiable {
    let id: String
    let name: String
    let monthlyUSD: Double
    let yearlyUSD: Double?
    let workLimits: [String: Int]?
    let monthlyProductID: String?
    let yearlyProductID: String?

    static let catalog: [Self] = {
        guard let url = Bundle.main.url(forResource: "CoveySubscriptionPlans", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }()

    static let productIDs: Set<String> = Set(catalog.flatMap {
        [$0.monthlyProductID, $0.yearlyProductID].compactMap { $0 }
    })

    static func name(for subscription: AccountQuotaOverview.Subscription?) -> String {
        guard let subscription else { return "Free" }
        return catalog.first(where: { $0.id == subscription.planId })?.name ?? subscription.name ?? subscription.planId
    }
}

struct SubscriptionActivation: Identifiable {
    let id: UInt64
    let owner: String
    let planName: String
}

@MainActor
final class AppStoreSubscriptions: ObservableObject {
    static let shared = AppStoreSubscriptions()
    static let changed = Notification.Name("CoveyAccountSubscriptionChanged")
    static let activated = Notification.Name("CoveyAppStoreSubscriptionActivated")

    @Published private(set) var products: [String: Product] = [:]
    @Published private(set) var loading = false
    @Published private(set) var transactionInProgress = false
    @Published private var sandboxConfirmation: (owner: String, plan: String)?

    func sandboxPlan(for owner: String) -> String? {
        sandboxConfirmation?.owner == owner ? sandboxConfirmation?.plan : nil
    }

    @MainActor
    private struct Account {
        let owner: String
        let identity: Int
        let service: AccountDataService

        init(model: AppModel) throws {
            owner = model.owner
            identity = model.identityGeneration
            service = try model.accountDataService()
        }

        func matches(_ model: AppModel) -> Bool {
            model.canUseAccount && model.owner == owner && model.identityGeneration == identity
        }
    }

    private struct Receipt: Hashable {
        let owner: String
        let transaction: UInt64
        let signedAt: Date
    }

    private struct PendingPurchase {
        let before: AccountQuotaOverview.Subscription?
    }

    private var submitting: [Receipt: Task<AccountDataService.StoreSync, Error>] = [:]
    private var delivered: [Receipt: AccountDataService.StoreSync] = [:]
    private var pendingPurchases: [String: PendingPurchase] = [:]
    private var lastActivation: [String: UInt64] = [:]
    private var observing = false

    enum Outcome {
        case purchased, pending, cancelled, syncing
        case sandbox(String)
    }

    struct Restoration {
        var count = 0
        var sandboxPlan: String?
    }

    struct PurchaseFailure: Error {
        enum Stage { case binding, purchase, synchronization }

        let stage: Stage
        let underlying: Error
    }

    func loadProducts() async throws {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let fetched = try await Product.products(for: SubscriptionOffer.productIDs)
            guard !Task.isCancelled else { return }
            let yearlyIDs = Set(SubscriptionOffer.catalog.compactMap(\.yearlyProductID))
            let available = fetched.filter { product in
                guard product.type == .autoRenewable, let period = product.subscription?.subscriptionPeriod,
                      period.value == 1 else { return false }
                return period.unit == (yearlyIDs.contains(product.id) ? .year : .month)
            }
            products = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0) })
        } catch {
            if !Task.isCancelled { products = [:] }
            throw error
        }
    }

    func purchase(_ product: Product, model: AppModel) async throws -> Outcome {
        guard SubscriptionOffer.productIDs.contains(product.id), !transactionInProgress else { return .cancelled }
        transactionInProgress = true
        defer { transactionInProgress = false }

        var stage = PurchaseFailure.Stage.binding
        do {
            let account = try Account(model: model)
            let binding = try await account.service.appStoreAccountToken()
            guard account.matches(model), !Task.isCancelled else { throw CancellationError() }
            stage = .purchase
            switch try await product.purchase(options: [.appAccountToken(binding.appAccountToken)]) {
            case .success(let verification):
                stage = .synchronization
                let synced: AccountDataService.StoreSync
                do {
                    synced = try await submit(verification, account: account, model: model)
                } catch where Self.isTemporarySyncError(error) {
                    Task { [weak self, weak model] in
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                        guard let self, let model, account.matches(model) else { return }
                        if let result = try? await self.submit(verification, account: account, model: model),
                           case .verified(let transaction) = verification, account.matches(model) {
                            self.announceActivation(transaction, owner: account.owner, before: binding.subscription, after: result.subscription)
                        }
                    }
                    return .syncing
                }
                if let plan = synced.sandboxPlan { return .sandbox(plan) }
                if case .verified(let transaction) = verification, account.matches(model) {
                    announceActivation(transaction, owner: account.owner, before: binding.subscription, after: synced.subscription)
                }
                return .purchased
            case .pending:
                pendingPurchases[account.owner + "|" + product.id] = PendingPurchase(before: binding.subscription)
                return .pending
            case .userCancelled:
                return .cancelled
            @unknown default:
                throw ChatError.invalidResponse(L10n.text("无法确认 App Store 购买结果。"))
            }
        } catch StoreKitError.userCancelled where stage == .purchase {
            return .cancelled
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PurchaseFailure(stage: stage, underlying: error)
        }
    }

    func restore(model: AppModel) async throws -> Restoration {
        guard !transactionInProgress else { return Restoration() }
        let account = try Account(model: model)
        transactionInProgress = true
        defer { transactionInProgress = false }

        try await AppStore.sync()
        guard account.matches(model), !Task.isCancelled else { throw CancellationError() }
        var restored = Restoration()
        var firstError: Error?
        for await result in StoreKit.Transaction.currentEntitlements {
            guard !Task.isCancelled, account.matches(model) else { throw CancellationError() }
            guard case .verified(let transaction) = result, SubscriptionOffer.productIDs.contains(transaction.productID) else { continue }
            do {
                let sync = try await submit(result, account: account, model: model, force: true)
                if let plan = sync.sandboxPlan { restored.sandboxPlan = plan }
                else { restored.count += 1 }
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if restored.count == 0, restored.sandboxPlan == nil, let firstError { throw firstError }
        return restored
    }

    func observeTransactions(model: AppModel) async {
        guard !observing else { return }
        observing = true
        defer { observing = false }
        for await result in StoreKit.Transaction.updates {
            guard !Task.isCancelled else { return }
            guard case .verified(let transaction) = result, SubscriptionOffer.productIDs.contains(transaction.productID),
                  let account = try? Account(model: model) else { continue }
            if let synced = try? await submit(result, account: account, model: model),
               transaction.reason == .purchase, account.matches(model),
               let pending = pendingPurchases.removeValue(forKey: account.owner + "|" + transaction.productID) {
                announceActivation(transaction, owner: account.owner, before: pending.before, after: synced.subscription)
            }
        }
    }

    func reconcile(model: AppModel) async {
        guard let account = try? Account(model: model) else { return }
        for await result in StoreKit.Transaction.unfinished {
            guard !Task.isCancelled, account.matches(model) else { return }
            guard case .verified(let transaction) = result, SubscriptionOffer.productIDs.contains(transaction.productID) else { continue }
            _ = try? await submit(result, account: account, model: model)
        }
        for await result in StoreKit.Transaction.currentEntitlements {
            guard !Task.isCancelled, account.matches(model) else { return }
            guard case .verified(let transaction) = result, SubscriptionOffer.productIDs.contains(transaction.productID) else { continue }
            _ = try? await submit(result, account: account, model: model)
        }
    }

    @discardableResult
    private func submit(_ result: VerificationResult<StoreKit.Transaction>, account: Account,
                        model: AppModel, force: Bool = false) async throws -> AccountDataService.StoreSync {
        guard account.matches(model) else { throw CancellationError() }
        guard case .verified(let transaction) = result, SubscriptionOffer.productIDs.contains(transaction.productID) else {
            throw ChatError.invalidResponse(L10n.text("无法验证 App Store 购买。"))
        }
        let receipt = Receipt(owner: account.owner, transaction: transaction.id, signedAt: transaction.signedDate)
        if !force, let synced = delivered[receipt] { return synced }
        if let task = submitting[receipt] { return try await task.value }

        let signedTransaction = result.jwsRepresentation
        let task = Task {
            let synced = try await account.service.syncAppStoreTransaction(signedTransaction)
            await transaction.finish()
            return synced
        }
        submitting[receipt] = task
        defer { submitting[receipt] = nil }
        let synced = try await task.value
        if delivered.count >= 128 { delivered.removeAll() }
        delivered[receipt] = synced
        if account.matches(model) {
            if let sandboxPlan = synced.sandboxPlan {
                sandboxConfirmation = (account.owner, sandboxPlan)
            } else {
                NotificationCenter.default.post(name: Self.changed, object: account.owner)
            }
        }
        return synced
    }

    private static func isTemporarySyncError(_ error: Error) -> Bool {
        if let error = error as? URLError { return error.code != .cancelled }
        if let error = error as? ChatError, case .http(let code, _, _) = error {
            return code == 429 || (500...599).contains(code)
        }
        return false
    }

    private func announceActivation(_ transaction: StoreKit.Transaction, owner: String,
                                    before: AccountQuotaOverview.Subscription?,
                                    after: AccountQuotaOverview.Subscription?) {
        let offers = SubscriptionOffer.catalog
        guard transaction.reason == .purchase, transaction.revocationDate == nil,
              after?.source == "app-store", lastActivation[owner] != transaction.id,
              let next = offers.firstIndex(where: { $0.id == after?.planId }),
              offers[next].monthlyProductID == transaction.productID || offers[next].yearlyProductID == transaction.productID
        else { return }
        if let before {
            let previous = offers.firstIndex(where: { $0.id == before.planId }) ?? Int.max
            guard next > previous || (next == previous && before.source != "app-store") else { return }
        }
        lastActivation[owner] = transaction.id
        NotificationCenter.default.post(name: Self.activated,
            object: SubscriptionActivation(id: transaction.id, owner: owner, planName: offers[next].name))
    }
}
