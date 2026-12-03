import StoreKit
import SwiftUI

/// The free week is over: subscribe to keep the coach. Also opened from
/// Account during the week ("See subscription plans"), where it can be closed.
/// Apple guideline 3.1.2: the price, the period, that it renews, and links
/// to the terms and the privacy policy are all on this screen.
struct PaywallView: View {
    @EnvironmentObject private var appModel: AppModel
    @ObservedObject private var store = BillingStore.shared
    @Environment(\.dismiss) private var dismiss

    /// Opened by choice (Account → See subscription plans): shows a close button.
    var dismissible = false

    @State private var selectedId = BillingStore.yearlyId
    @State private var confirmDelete = false

    var body: some View {
        ZStack {
            PaperBackground().ignoresSafeArea()

            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: MyoTheme.Spacing.lg) {
                        if dismissible {
                            HStack {
                                Spacer()
                                Button("Close") { dismiss() }
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(MyoColor.Text.secondary.color)
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                        }

                        Text(title)
                            .myoStyle(.title)
                            .foregroundStyle(MyoColor.Text.primary.color)
                            .fixedSize(horizontal: false, vertical: true)

                        Text("MYO's coach runs on AI that costs money every time it thinks or speaks. A subscription keeps it coaching you.")
                            .myoStyle(.body)
                            .foregroundStyle(MyoColor.Text.secondary.color)
                            .fixedSize(horizontal: false, vertical: true)

                        MyoGroupCard {
                            MyoSectionLabel(text: "What you keep")
                            point("A coach you talk to, set by set")
                            point("A plan that changes as you do")
                            point("Rep counting, rest timing and your history")
                        }

                        if store.products.isEmpty {
                            // Stacked, not side by side: at large text the
                            // button squeezed the message into a thin column.
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: MyoTheme.Spacing.sm) {
                                    if store.loadingProducts { ProgressView() }
                                    Text(store.loadingProducts ? "Loading plans…" : "Plans didn't load. Check your connection.")
                                        .myoStyle(.body)
                                        .foregroundStyle(MyoColor.Text.secondary.color)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if !store.loadingProducts {
                                    Button("Try again") { Task { await store.loadProducts() } }
                                        .font(.body.weight(.semibold))
                                        .frame(minHeight: 44)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            VStack(spacing: MyoTheme.Spacing.sm) {
                                ForEach(store.products, id: \.id) { product in
                                    planRow(product)
                                }
                            }
                        }

                        if let message = store.message ?? (dismissible ? nil : appModel.errorMessage) {
                            Text(message)
                                .myoStyle(.body)
                                .foregroundStyle(MyoColor.redPen)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if dismissible, appModel.entitlement?.isTrial == true {
                            Text("Subscribing now starts the paid period today; the rest of the free week isn't added on.")
                                .font(.footnote)
                                .foregroundStyle(MyoColor.Text.secondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text("Payment is charged to your Apple Account when you confirm. The subscription renews automatically at the same price unless you cancel at least 24 hours before the end of the period. Manage or cancel any time in your Apple Account settings.")
                            .font(.footnote)
                            .foregroundStyle(MyoColor.Text.secondary.color)
                            .fixedSize(horizontal: false, vertical: true)

                        linkRow {
                            Link("Terms of use", destination: MyoLinks.termsOfUse)
                                .frame(minHeight: 44)
                            Link("Privacy policy", destination: MyoLinks.privacyPolicy)
                                .frame(minHeight: 44)
                        }
                        .font(.footnote.weight(.semibold))

                        if !dismissible {
                            // The paywall stands in front of Account, so the
                            // ways out live here too.
                            linkRow {
                                Button("Sign out") { appModel.signOut() }
                                    .frame(minHeight: 44)
                                Button(appModel.isOnboardingBusy ? "Deleting…" : "Delete account…") { confirmDelete = true }
                                    .disabled(appModel.isOnboardingBusy)
                                    .frame(minHeight: 44)
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(MyoColor.Text.secondary.color)
                        }
                    }
                    .padding(.horizontal, MyoTheme.Spacing.lg)
                    .padding(.top, MyoTheme.Spacing.xl)
                    .padding(.bottom, MyoTheme.Spacing.lg)
                }
                // Keeps scrolled text from sliding up under the clock.
                .padding(.top, 1)

                MyoHairline()
                VStack(spacing: MyoTheme.Spacing.sm) {
                    Button {
                        guard let product = selected else { return }
                        Task {
                            await store.purchase(product)
                            if dismissible, appModel.entitlement?.isSubscribed == true { dismiss() }
                        }
                    } label: {
                        HStack(spacing: MyoTheme.Spacing.sm) {
                            if store.isBusy { ProgressView().tint(MyoTheme.Colors.cream) }
                            Text(selected.map { "Subscribe for \(Self.priceLine($0))" } ?? "Subscribe")
                                .font(.body.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(MyoTheme.Colors.cream)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(MyoTheme.Colors.ink.opacity(selected == nil ? 0.4 : 1), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(selected == nil || store.isBusy)

                    Button {
                        Task {
                            await store.restore()
                            if dismissible, appModel.entitlement?.isSubscribed == true { dismiss() }
                        }
                    } label: {
                        Text("Restore purchases")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(MyoColor.Text.secondary.color)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isBusy)
                }
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, MyoTheme.Spacing.lg)
                .padding(.top, MyoTheme.Spacing.sm)
                .padding(.bottom, MyoTheme.Spacing.lg)
            }
        }
        .task {
            store.clearMessage()
            await store.loadProducts()
        }
        .confirmationDialog("Delete your account and everything in it?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete account", role: .destructive) { Task { await appModel.deleteAccount() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone. An App Store subscription is cancelled separately, in your Apple Account settings.")
        }
    }

    private var title: String {
        if let entitlement = appModel.entitlement, entitlement.isTrial {
            let days = entitlement.trialDaysLeft
            return days == 1 ? "1 day left in your free week" : "\(days) days left in your free week"
        }
        return "Your free week is over"
    }

    private var selected: Product? {
        store.products.first { $0.id == selectedId } ?? store.products.first
    }

    /// Two small links side by side; one under the other when the text is
    /// too large for both to fit on a line.
    private func linkRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let links = content()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: MyoTheme.Spacing.lg) { links }
            VStack(alignment: .leading, spacing: 0) { links }
        }
    }

    private func point(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: MyoTheme.Spacing.sm) {
            Image(systemName: "checkmark")
                .font(.footnote.weight(.bold))
                .foregroundStyle(MyoTheme.Colors.coachAmber)
                .accessibilityHidden(true)
            Text(text)
                .myoStyle(.body)
                .foregroundStyle(MyoColor.Text.primary.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func planRow(_ product: Product) -> some View {
        let isOn = product.id == (selected?.id ?? "")
        return Button { selectedId = product.id } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(product.id == BillingStore.yearlyId ? "Yearly" : "Monthly")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoColor.Text.primary.color)
                    Text(Self.priceLine(product))
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(MyoColor.Text.secondary.color)
                }
                Spacer()
                Image(systemName: isOn ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(isOn ? MyoTheme.Colors.ink : MyoColor.Text.secondary.color)
            }
            .padding(MyoTheme.Spacing.md)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(isOn ? MyoTheme.Colors.ink : MyoColor.hairline, lineWidth: isOn ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(product.id == BillingStore.yearlyId ? "Yearly" : "Monthly"), \(Self.priceLine(product))")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// "$39.99 a year", "$4.99 a month": the App Store's own price for
    /// this storefront, with the period it is charged for.
    static func priceLine(_ product: Product) -> String {
        guard let period = product.subscription?.subscriptionPeriod else { return product.displayPrice }
        let unit: String
        switch period.unit {
        case .day: unit = "day"
        case .week: unit = "week"
        case .month: unit = "month"
        case .year: unit = "year"
        @unknown default: unit = "period"
        }
        return period.value == 1 ? "\(product.displayPrice) a \(unit)" : "\(product.displayPrice) every \(period.value) \(unit)s"
    }
}
