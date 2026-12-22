import Foundation
import RevenueCat

/// RevenueCat-backed plan state: packages from `Offerings.current`
/// (offering "default", entitlement `pro`, products palmy.pro.monthly /
/// palmy.pro.yearly — prices are still placeholders until the owner wires
/// App Store Connect). Purchases require a signed-in account so the plan
/// lands on `app_user_id` = our user id; after any entitlement change we
/// ask the Worker to pull the subscriber (`POST /v1/plan/refresh`) and
/// refresh usage. Server quotas stay authoritative for metering.
@MainActor @Observable
final class PlanManager {
    private(set) var monthly: Package?
    private(set) var yearly: Package?
    private(set) var purchasing = false
    var loadError: String?

    private var updatesTask: Task<Void, Never>?
    private weak var env: AppEnvironment?

    func attach(env: AppEnvironment) {
        self.env = env
        guard available, updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await info in Purchases.shared.customerInfoStream {
                await self?.onCustomerInfo(info)
            }
        }
    }

    func stopObserving() {
        updatesTask?.cancel()
        updatesTask = nil
    }

    var available: Bool { env?.revenueCatAvailable == true && Purchases.isConfigured }

    var monthlyProduct: StoreProduct? { monthly?.storeProduct }
    var yearlyProduct: StoreProduct? { yearly?.storeProduct }

    /// "Save X%" — yearly vs 12 × monthly, from the localized prices.
    var yearlySavingsPercent: Int? {
        guard let m = monthlyProduct?.price, let y = yearlyProduct?.price,
              m > 0 else { return nil }
        let save = 1 - (y / (m * 12))
        return max(0, Int((save as NSDecimalNumber).doubleValue * 100 + 0.5))
    }

    func load() async {
        guard available else { loadError = "unavailable"; return }
        do {
            let offerings = try await Purchases.shared.offerings()
            let current = offerings.current
            monthly = current?.monthly
                ?? current?.availablePackages.first { $0.storeProduct.productIdentifier == "palmy.pro.monthly" }
            yearly = current?.annual
                ?? current?.availablePackages.first { $0.storeProduct.productIdentifier == "palmy.pro.yearly" }
            loadError = current == nil ? "no_offerings" : nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// Purchases require sign-in so RevenueCat lands on our user id; a
    /// signed-out tap runs Continue with Google first, then resumes.
    func purchase(_ package: Package, env: AppEnvironment) async -> Bool {
        guard available else { return false }
        purchasing = true
        defer { purchasing = false }
        do {
            if env.cloudUser == nil {
                try await env.signInWithGoogle()
            }
            let result = try await Purchases.shared.purchase(package: package)
            if result.userCancelled { return false }
            await onCustomerInfo(result.customerInfo)
            return true
        } catch {
            loadError = error.localizedDescription
            return false
        }
    }

    func restore(env: AppEnvironment) async {
        guard available else { return }
        purchasing = true
        defer { purchasing = false }
        if let info = try? await Purchases.shared.restorePurchases() {
            await onCustomerInfo(info)
        }
    }

    private func onCustomerInfo(_ info: CustomerInfo) async {
        guard let env else { return }
        if info.entitlements.all.first(where: {
            $0.key.lowercased() == env.rcEntitlement.lowercased()
        })?.value.isActive == true {
            await env.planUpdated()
        } else {
            await env.refreshUsage()
        }
    }
}
