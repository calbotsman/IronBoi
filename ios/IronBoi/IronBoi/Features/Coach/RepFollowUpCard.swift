import SwiftUI

/// After a workout where your sets kept ending on a different count than
/// planned (10 where the plan said 15), Coach asks once whether that's your
/// number now. Nothing changes in the plan until you say keep.
struct RepFollowUpCard: View {
    @EnvironmentObject private var appModel: AppModel
    let suggestions: [RepSuggestion]

    var body: some View {
        VStack(alignment: .leading, spacing: MyoTheme.Spacing.md) {
            Text("Workout done · next time")
                .myoStyle(.label)
                .textCase(.uppercase)
                .foregroundStyle(MyoColor.redPen)
            Text(title)
                .font(.system(.title2).weight(.bold))
                .foregroundStyle(MyoColor.Text.primary.color)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                ForEach(Array(suggestions.enumerated()), id: \.offset) { index, s in
                    if index > 0 { MyoHairline() }
                    HStack {
                        Text(s.exerciseName)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(MyoColor.Text.primary.color)
                        Spacer()
                        Text("\(s.fromReps) → \(s.toReps) reps")
                            .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            .foregroundStyle(s.toReps > s.fromReps ? MyoTheme.Colors.ochre : MyoColor.Text.secondary.color)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(s.exerciseName): \(s.toReps) reps instead of \(s.fromReps)")
                }
            }

            HStack(spacing: MyoTheme.Spacing.sm) {
                Button {
                    appModel.dismissRepSuggestions()
                } label: {
                    Text("Not now")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoColor.Text.secondary.color)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .overlay(Capsule().stroke(MyoColor.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: 130)

                Button {
                    Task { await appModel.applyRepSuggestions(suggestions) }
                } label: {
                    HStack(spacing: MyoTheme.Spacing.sm) {
                        if appModel.isWorkoutBusy { ProgressView().tint(MyoTheme.Colors.cream) }
                        Text("Keep for next time").font(.body.weight(.semibold))
                    }
                    .foregroundStyle(MyoTheme.Colors.cream)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(MyoTheme.Colors.ink, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(appModel.isWorkoutBusy)
            }
        }
        .padding(MyoTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .myoCard()
        .shadow(color: MyoTheme.Colors.shadow.opacity(0.10), radius: 28, y: 10)
    }

    private var title: String {
        if suggestions.count == 1, let s = suggestions.first {
            return "You stopped at \(s.toReps). Make that your number?"
        }
        return "Make these your numbers?"
    }
}
