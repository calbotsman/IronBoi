import SwiftUI

/// After a workout where your sets kept ending on a different count than
/// planned (10 where the plan said 15), Coach asks once whether that's your
/// number now. Nothing changes in the plan until you say keep.
struct RepFollowUpCard: View {
    @EnvironmentObject private var appModel: AppModel
    let suggestions: [RepSuggestion]
    @Environment(\.dynamicTypeSize) private var typeSize
    /// At accessibility text sizes a name and its change don't fit on one
    /// line, and neither do the two buttons: stack them.
    private var stacked: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        VStack(alignment: .leading, spacing: MyoTheme.Spacing.md) {
            Text("Workout done · next time")
                .myoStyle(.label)
                .textCase(.uppercase)
                .foregroundStyle(MyoColor.redPen)
                .fixedSize(horizontal: false, vertical: true)
            Text(title)
                .font(.system(.title2).weight(.bold))
                .foregroundStyle(MyoColor.Text.primary.color)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                ForEach(Array(suggestions.enumerated()), id: \.offset) { index, s in
                    if index > 0 { MyoHairline() }
                    row(name: s.exerciseName) {
                        Text("\(s.fromReps) → \(s.toReps) reps")
                            .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            .foregroundStyle(s.toReps > s.fromReps ? MyoTheme.Colors.ochre : MyoColor.Text.secondary.color)
                            .lineLimit(stacked ? 2 : 1)
                            .fixedSize(horizontal: !stacked, vertical: stacked)
                    }
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(s.exerciseName): \(s.toReps) reps instead of \(s.fromReps)")
                }
            }

            if stacked {
                // Large text: one under the other, the yes on top, so
                // neither label is cut short.
                VStack(spacing: MyoTheme.Spacing.sm) {
                    keepButton
                    notNowButton
                }
            } else {
                HStack(spacing: MyoTheme.Spacing.sm) {
                    notNowButton.frame(maxWidth: 130)
                    keepButton
                }
            }
        }
        .padding(MyoTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .myoCard()
        .shadow(color: MyoTheme.Colors.shadow.opacity(0.10), radius: 28, y: 10)
        // The coach screen doesn't scroll, so the card stops growing at the
        // first accessibility size; past that it ran off the screen.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var notNowButton: some View {
        Button {
            appModel.dismissRepSuggestions()
        } label: {
            Text("Not now")
                .font(.body.weight(.semibold))
                .foregroundStyle(MyoColor.Text.secondary.color)
                .padding(.vertical, MyoTheme.Spacing.sm)
                .frame(maxWidth: .infinity, minHeight: 50)
                .overlay(Capsule().stroke(MyoColor.hairline, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var keepButton: some View {
        Button {
            Task { await appModel.applyRepSuggestions(suggestions) }
        } label: {
            HStack(spacing: MyoTheme.Spacing.sm) {
                if appModel.isWorkoutBusy { ProgressView().tint(MyoTheme.Colors.cream) }
                Text("Keep for next time")
                    .font(.body.weight(.semibold))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(MyoTheme.Colors.cream)
            .padding(.vertical, MyoTheme.Spacing.sm)
            .padding(.horizontal, stacked ? MyoTheme.Spacing.md : 0)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(MyoTheme.Colors.ink, in: RoundedRectangle(cornerRadius: 25, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(appModel.isWorkoutBusy)
    }

    private func row<Change: View>(name: String, @ViewBuilder change: () -> Change) -> some View {
        let nameText = Text(name)
            .font(.body.weight(.semibold))
            .foregroundStyle(MyoColor.Text.primary.color)
            .fixedSize(horizontal: false, vertical: true)
        return Group {
            if stacked {
                VStack(alignment: .leading, spacing: 2) { nameText; change() }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack { nameText; Spacer(); change() }
            }
        }
    }

    private var title: String {
        if suggestions.count == 1, let s = suggestions.first {
            return "You stopped at \(s.toReps). Make that your number?"
        }
        return "Make these your numbers?"
    }
}
