import SwiftUI

/// Where the app's public pages live. One place, so the sign-in screen, the
/// consent screen and the Account card can't drift apart.
enum MyoLinks {
    static let privacyPolicy = URL(string: "https://iron-boi.vercel.app/privacy-policy.html")!
    static let support = URL(string: "https://iron-boi.vercel.app/support.html")!
    /// Apple's standard licence agreement (EULA), which MYO uses as its terms.
    static let termsOfUse = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
}

/// Apple guideline 5.1.2(i): say which third-party AI gets personal data and
/// get a yes before any of it is sent. Asked once per account on this phone,
/// before onboarding (the first thing that talks to the coach).
enum AIConsent {
    /// Bump when what is sent, or who it is sent to, changes: everyone is
    /// asked again.
    static let version = 1

    static func key(for userId: String) -> String { "aiConsent.v\(version).\(userId)" }

    static func isGiven(for userId: String) -> Bool {
        UserDefaults.standard.bool(forKey: key(for: userId))
    }

    static func give(for userId: String) {
        UserDefaults.standard.set(true, forKey: key(for: userId))
    }

    static func clear(for userId: String) {
        UserDefaults.standard.removeObject(forKey: key(for: userId))
    }
}

struct AIConsentView: View {
    let onAgree: () -> Void
    let onDecline: () -> Void
    /// Signing in already made an account; saying no must be able to remove it.
    var onDelete: (() -> Void)? = nil

    @State private var confirmDelete = false

    var body: some View {
        ZStack {
            PaperBackground().ignoresSafeArea()

            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: MyoTheme.Spacing.lg) {
                        Text("Before you start")
                            .myoStyle(.title)
                            .foregroundStyle(MyoColor.Text.primary.color)

                        Text("MYO's coach is an AI run by other companies. To coach you, the app sends them your information.")
                            .myoStyle(.body)
                            .foregroundStyle(MyoColor.Text.secondary.color)

                        MyoGroupCard {
                            MyoSectionLabel(text: "Who gets it")
                            row("Google", "Gemini writes the coach's replies and makes its voice.")
                            MyoHairline()
                            row("OpenRouter", "Passes your messages to Google's Gemini.")
                            MyoHairline()
                            row("OpenAI or Google", "Runs live voice while you talk with the coach.")
                        }

                        MyoGroupCard {
                            MyoSectionLabel(text: "What is sent")
                            Text("What you say and type. Your profile: age, sex or gender, height, weight, injuries and your health-screen answers. Your plan and workouts, heart rate during a workout, and what the coach remembers about you.")
                                .myoStyle(.body)
                                .foregroundStyle(MyoColor.Text.secondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text("It is used to answer you. It is not sold and not used for ads.")
                            .myoStyle(.body)
                            .foregroundStyle(MyoColor.Text.secondary.color)

                        Text("MYO is training guidance, not medical advice. Check with a doctor before you start if you have a health condition.")
                            .myoStyle(.body)
                            .foregroundStyle(MyoColor.Text.secondary.color)
                            .fixedSize(horizontal: false, vertical: true)

                        if BillingStore.sellingEnabled {
                            Text("MYO is free for 7 days. After that it needs a subscription, shown with its price before you pay anything.")
                                .myoStyle(.body)
                                .foregroundStyle(MyoColor.Text.secondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if onDelete != nil {
                            Button("Delete my account instead…") { confirmDelete = true }
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(MyoColor.Text.secondary.color)
                                .frame(minHeight: 44)
                        }

                    }
                    .padding(.horizontal, MyoTheme.Spacing.lg)
                    .padding(.top, MyoTheme.Spacing.xl)
                    .padding(.bottom, MyoTheme.Spacing.lg)
                }
                // Keeps scrolled text from sliding up under the clock.
                .padding(.top, 1)

                // Pinned under the scrolling text, so the policy link and both
                // answers are always on screen at any phone or text size.
                MyoHairline()
                VStack(spacing: MyoTheme.Spacing.sm) {
                    Link("Read the privacy policy", destination: MyoLinks.privacyPolicy)
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)

                    Button(action: onAgree) {
                        Text("I agree")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(MyoTheme.Colors.cream)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .background(MyoTheme.Colors.ink, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(action: onDecline) {
                        Text("No thanks, sign me out")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(MyoColor.Text.secondary.color)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                // The pinned controls stop growing here so the text above keeps
                // most of the screen at the largest accessibility sizes.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, MyoTheme.Spacing.lg)
                .padding(.top, MyoTheme.Spacing.sm)
                .padding(.bottom, MyoTheme.Spacing.lg)
            }
        }
        .confirmationDialog(deleteDialogTitle, isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete account", role: .destructive) { onDelete?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the account that signing in created. This can't be undone.")
        }
    }

    private var deleteDialogTitle: String { "Delete your account?" }

    private func row(_ who: String, _ what: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(who)
                .font(.body.weight(.semibold))
                .foregroundStyle(MyoColor.Text.primary.color)
            Text(what)
                .myoStyle(.body)
                .foregroundStyle(MyoColor.Text.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
