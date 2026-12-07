import StoreKit
import SwiftUI

/// MYO Pro. Shown when a workout is started with the free week over and no
/// subscription, once at launch after the week ends, and from the You
/// screen. Guideline 3.1.2: title, length and price of each plan, Restore,
/// and the Terms of Use (Apple's standard EULA) and Privacy Policy links.
struct PaywallView: View {
    @EnvironmentObject private var appModel: AppModel
    @ObservedObject private var store = SubscriptionStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var selected = MYOProducts.yearly

    static let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let privacyURL = URL(string: "https://iron-boi.vercel.app/privacy-policy.html")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MyoTheme.Spacing.lg) {
                header
                perks
                plans
                buyButton
                if let message = store.message {
                    Text(message)
                        .myoStyle(.detail)
                        .foregroundStyle(MyoColor.Text.secondary.color)
                        .accessibilityIdentifier("paywall.message")
                }
                footer
            }
            .padding(.horizontal, MyoTheme.Spacing.lg)
            .padding(.top, MyoTheme.Spacing.xl)
            .padding(.bottom, MyoTheme.Spacing.lg)
        }
        .background(PaperBackground().ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(MyoColor.Text.secondary.color)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .padding(.trailing, MyoTheme.Spacing.sm)
        }
        .task {
            if store.plans.isEmpty { await store.loadProducts() }
        }
        .onChange(of: store.isSubscribed) { _, subscribed in
            if subscribed {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            }
        }
    }

    // MARK: - Pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: MyoTheme.Spacing.sm) {
            MyoSectionLabel(text: "MYO Pro")
            Text(store.trialActive ? "Keep your coach." : "Your free week is up.")
                .myoStyle(.display)
                .foregroundStyle(MyoColor.Text.primary.color)
                .fixedSize(horizontal: false, vertical: true)
            Text(store.trialActive
                 ? "\(store.trial.daysLeft()) \(store.trial.daysLeft() == 1 ? "day" : "days") left of your free week. Subscribe to keep training with MYO after it."
                 : "Subscribe to keep training with MYO. Your plan, history and everything your coach knows about you are right where you left them.")
                .myoStyle(.body)
                .foregroundStyle(MyoColor.Text.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var perks: some View {
        VStack(alignment: .leading, spacing: MyoTheme.Spacing.sm) {
            perk("waveform", "A voice coach in your ear for every set")
            perk("list.bullet.rectangle", "A plan that adapts to how training goes")
            perk("brain.head.profile", "A coach that remembers you, week to week")
        }
    }

    private func perk(_ icon: String, _ text: String) -> some View {
        HStack(spacing: MyoTheme.Spacing.sm) {
            Image(systemName: icon)
                .foregroundStyle(MyoColor.Action.primary.color)
                .frame(width: 24)
            Text(text)
                .myoStyle(.body)
                .foregroundStyle(MyoColor.Text.primary.color)
        }
    }

    @ViewBuilder private var plans: some View {
        if store.plans.isEmpty {
            HStack(spacing: MyoTheme.Spacing.sm) {
                if store.productsFailed {
                    Text("Couldn't reach the App Store.")
                        .myoStyle(.body)
                        .foregroundStyle(MyoColor.Text.secondary.color)
                    Spacer()
                    Button("Try again") { Task { await store.loadProducts() } }
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoColor.redPen)
                } else {
                    ProgressView().tint(MyoTheme.Colors.ink)
                    Text("Loading plans…")
                        .myoStyle(.body)
                        .foregroundStyle(MyoColor.Text.secondary.color)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
        } else {
            VStack(spacing: MyoTheme.Spacing.sm) {
                ForEach(store.plans) { plan in
                    planRow(plan)
                }
            }
        }
    }

    private func planRow(_ plan: SubscriptionPlan) -> some View {
        let isSelected = selected == plan.id
        let yearly = plan.isYearly
        return Button {
            selected = plan.id
        } label: {
            HStack(alignment: .center, spacing: MyoTheme.Spacing.md) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? MyoColor.Action.primary.color : MyoColor.Text.tertiary.color)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: MyoTheme.Spacing.sm) {
                        Text(yearly ? "Yearly" : "Monthly")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(MyoColor.Text.primary.color)
                        if yearly, let saving = yearlySaving {
                            Text("Save \(saving)%")
                                .myoStyle(.label)
                                .textCase(.uppercase)
                                .foregroundStyle(MyoColor.onAction)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(MyoColor.Action.primary.color, in: Capsule())
                                .fixedSize()
                        }
                    }
                    Text(yearly ? perMonthLine(plan) : "Month to month")
                        .myoStyle(.detail)
                        .foregroundStyle(MyoColor.Text.secondary.color)
                }
                Spacer()
                Text("\(plan.displayPrice)/\(yearly ? "yr" : "mo")")
                    .myoStyle(.numeric)
                    .fixedSize()
                    .foregroundStyle(MyoColor.Text.primary.color)
            }
            .padding(MyoTheme.Spacing.md)
            .background(isSelected ? MyoColor.Surface.pressed.color : MyoColor.Surface.elevated.color)
            .overlay(
                RoundedRectangle(cornerRadius: MyoTheme.Radius.card, style: .continuous)
                    .stroke(isSelected ? MyoColor.Action.primary.color : MyoColor.hairline, lineWidth: isSelected ? 1.5 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: MyoTheme.Radius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("paywall.plan.\(yearly ? "yearly" : "monthly")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var selectedPlan: SubscriptionPlan? { store.plans.first { $0.id == selected } }

    private var buyButton: some View {
        Button {
            guard let plan = selectedPlan else { return }
            Task { await store.purchase(plan, accountId: appModel.user?.uid) }
        } label: {
            HStack(spacing: MyoTheme.Spacing.sm) {
                if store.busy == selected { ProgressView().tint(MyoTheme.Colors.cream) }
                Text("Subscribe")
                    .font(.body.weight(.semibold))
            }
            .foregroundStyle(MyoTheme.Colors.cream)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(MyoTheme.Colors.ink, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(selectedPlan == nil || store.busy != nil)
        .opacity(selectedPlan == nil ? 0.4 : 1)
        .accessibilityIdentifier("paywall.subscribe")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: MyoTheme.Spacing.md) {
            HStack(spacing: MyoTheme.Spacing.lg) {
                Button {
                    Task { await store.restore() }
                } label: {
                    HStack(spacing: 6) {
                        if store.busy == "restore" { ProgressView().controlSize(.small) }
                        Text("Restore purchases")
                    }
                }
                .disabled(store.busy != nil)
                .accessibilityIdentifier("paywall.restore")
                Button("Terms of Use") { openURL(Self.termsURL) }
                Button("Privacy Policy") { openURL(Self.privacyURL) }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(MyoColor.Text.primary.color)

            Text(legal)
                .myoStyle(.detail)
                .foregroundStyle(MyoColor.Text.tertiary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, MyoTheme.Spacing.sm)
    }

    private var legal: String {
        let monthly = store.plans.first { $0.id == MYOProducts.monthly }?.displayPrice ?? "$4.99"
        let yearly = store.plans.first { $0.id == MYOProducts.yearly }?.displayPrice ?? "$39.99"
        return "MYO Pro is an auto-renewing subscription: \(monthly) a month or \(yearly) a year. "
            + "Payment is charged to your Apple ID when you confirm. It renews automatically at the same price "
            + "unless you cancel at least 24 hours before the end of the current period. Manage or cancel any time "
            + "in your App Store account settings."
    }

    // MARK: - Prices

    /// How much yearly saves over twelve months, rounded down.
    private var yearlySaving: Int? {
        guard let month = store.plans.first(where: { $0.id == MYOProducts.monthly })?.price,
              let year = store.plans.first(where: { $0.id == MYOProducts.yearly })?.price,
              month > 0 else { return nil }
        let saving = (1 - (year as NSDecimalNumber).doubleValue / ((month as NSDecimalNumber).doubleValue * 12)) * 100
        return saving >= 1 ? Int(saving) : nil
    }

    private func perMonthLine(_ plan: SubscriptionPlan) -> String {
        let perMonth = plan.price / 12
        return "\(perMonth.formatted(plan.format)) a month"
    }
}

/// Membership on the You screen: where you stand, and the way to change it.
struct MembershipCard: View {
    @EnvironmentObject private var appModel: AppModel
    @ObservedObject private var store = SubscriptionStore.shared
    @State private var manage = false

    var body: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "Membership")
            Text(status)
                .myoStyle(.body)
                .foregroundStyle(MyoColor.Text.primary.color)
                .fixedSize(horizontal: false, vertical: true)
            if store.isSubscribed {
                row("Manage subscription", icon: "creditcard") { manage = true }
            } else {
                row("See plans", icon: "sparkles") { appModel.showPaywall = true }
                MyoHairline()
                row(store.busy == "restore" ? "Restoring…" : "Restore purchases", icon: "arrow.clockwise") {
                    Task { await store.restore() }
                }
            }
            if let message = store.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(MyoColor.Text.tertiary.color)
            }
        }
        .manageSubscriptionsSheet(isPresented: $manage)
    }

    private var status: String {
        if store.isSubscribed {
            return store.activeProductID == MYOProducts.yearly ? "MYO Pro, yearly." : "MYO Pro, monthly."
        }
        if store.trialActive {
            let days = store.trial.daysLeft()
            return "Free week: \(days) \(days == 1 ? "day" : "days") left."
        }
        return "Your free week is over. Subscribe to keep training."
    }

    private func row(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(MyoTheme.Colors.ink)
                Spacer()
                Image(systemName: icon)
                    .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.busy != nil)
    }
}
