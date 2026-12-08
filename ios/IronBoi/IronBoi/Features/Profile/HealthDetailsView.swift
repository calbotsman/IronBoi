import Charts
import SwiftUI

/// "From your devices": everything MYO knows from your wearables and Apple
/// Health, with the detail behind each number. Opened from the heart rate
/// in the workout pill, and from You → Training.
struct HealthDetailsView: View {
    @EnvironmentObject private var appModel: AppModel
    @ObservedObject private var hub = HeartRateHub.shared
    @ObservedObject private var health = HealthSync.shared
    @ObservedObject private var strap = HeartStrapConnector.shared

    @State private var details: HealthDetails?
    @State private var loading = true
    @State private var now = Date()
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MyoTheme.Spacing.xl) {
                heartCard
                if health.recoveryEnabled {
                    recoveryCard
                    if let details {
                        metricCard(title: "Resting heart rate", metric: details.restingHr, unit: "bpm",
                                   format: { "\(Int($0.rounded()))" },
                                   about: "Your heart at rest, measured while you're still. Higher than your usual can mean illness, stress, heat or a hard week.")
                        metricCard(title: "Heart rate variability", metric: details.hrv, unit: "ms",
                                   format: { "\(Int($0.rounded()))" },
                                   about: "The small gaps between beats (SDNN). Lower than your usual often means your body is still recovering. Wrist readings are noisy, so one low day isn't much on its own.")
                        metricCard(title: "Sleep", metric: details.sleep, unit: "h",
                                   format: HealthDetails.hoursMinutes,
                                   about: "Time actually asleep in the 24 hours before now, naps included. Under 6 hours counts as short.")
                    } else if !loading {
                        emptyCard
                    }
                } else if health.isAvailable {
                    recoveryOffCard
                }
                sourcesCard
                Text("Read on this phone from Apple Health and your paired devices. Only Coach's short recovery summary goes with your messages to write a reply, and it isn't kept.")
                    .font(.caption)
                    .foregroundStyle(MyoColor.Text.tertiary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(MyoTheme.Spacing.md)
        }
        .background(PaperBackground())
        .navigationTitle("From your devices")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load(force: true) }
        .onReceive(clock) { now = $0 }
    }

    private func load(force: Bool = false) async {
        loading = true
        details = await health.readDetails()
        await appModel.refreshRecovery(force: force)
        loading = false
    }

    // MARK: - Heart rate

    /// A live reading during a workout; otherwise the last one Health has.
    private var liveSample: HeartSample? {
        hub.latest.flatMap { now.timeIntervalSince($0.at) <= WorkoutVitals.freshFor ? $0 : nil }
    }

    private var heartCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: liveSample != nil ? "Heart rate, live" : "Heart rate")
            if let sample = liveSample {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "heart.fill")
                        .font(.title3)
                        .foregroundStyle(MyoTheme.Colors.coachAmber)
                        .symbolEffect(.pulse, options: .repeating)
                    Text("\(sample.bpm)")
                        .font(.system(size: 52, weight: .semibold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                        .fixedSize()
                        .contentTransition(.numericText())
                    Text("bpm")
                        .font(.headline)
                        .foregroundStyle(MyoColor.Text.secondary.color)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Heart rate \(sample.bpm) beats per minute")
                if let zone = hub.zone {
                    MyoValueRow(label: "Zone") { value("Zone \(zone) · \(Self.zoneName(zone))") }
                }
                if let trend = sample.trend {
                    MyoValueRow(label: "Last minute") { value(Self.trendWords(trend)) }
                }
                if let peak = hub.sessionPeak {
                    MyoValueRow(label: "Highest this workout") { value("\(peak) bpm") }
                }
                if let drop = sample.recoveryDrop60 {
                    MyoValueRow(label: "Drop in the first minute of rest") { value("\(drop) bpm") }
                }
                MyoValueRow(label: "Read from") { value(Self.deviceName(sample.source, strap: strap.pairedName)) }
            } else if let last = details?.lastHeart {
                MyoValueRow(label: "Last reading") { value("\(last.bpm) bpm") }
                MyoValueRow(label: "When") { value(last.at.formatted(.relative(presentation: .named))) }
                if let source = last.source {
                    MyoValueRow(label: "From") { value(source) }
                }
                note("Live heart rate shows here during a workout, from an Apple Watch, a heart strap or AirPods that measure it.")
            } else {
                note("Live heart rate shows here during a workout, from an Apple Watch, a heart strap or AirPods that measure it.")
            }
        }
    }

    // MARK: - Recovery

    private var recoveryCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "What Coach makes of today")
            Text(HealthDetails.verdict(appModel.recovery ?? details?.summary))
                .font(.body.weight(.medium))
                .foregroundStyle(MyoColor.Text.primary.color)
                .fixedSize(horizontal: false, vertical: true)
            note("Coach only calls recovery low when two of these agree: resting heart rate up 7+, HRV down 20%+, under 6 hours of sleep. Compared with your own last four weeks.")
        }
    }

    private func metricCard(title: String, metric: HealthDetails.Metric, unit: String,
                            format: @escaping (Double) -> String, about: String) -> some View {
        MyoGroupCard {
            MyoSectionLabel(text: title)
            if let today = metric.today {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(format(today))
                        .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                        .fixedSize()
                    if unit != "h" {
                        Text(unit).font(.subheadline).foregroundStyle(MyoColor.Text.secondary.color)
                    }
                    Spacer(minLength: 0)
                    if metric.flagged {
                        Text("Flagged")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(MyoTheme.Colors.ochreLight)
                            .clipShape(Capsule())
                    }
                }
                if let line = HealthDetails.comparison(today: today, usual: metric.usual,
                                                        unit: unit == "h" ? "h" : unit, decimals: unit == "h" ? 1 : 0) {
                    Text(line).font(.subheadline).foregroundStyle(MyoColor.Text.secondary.color)
                }
            } else {
                note("Nothing in the last 24 hours.")
            }
            if let usual = metric.usual {
                MyoValueRow(label: "Your usual") { value(unit == "h" ? format(usual) : "\(format(usual)) \(unit)") }
            }
            if metric.days.count >= 2 {
                trendChart(metric, format: format)
            }
            if !metric.sources.isEmpty {
                MyoValueRow(label: "From") { value(metric.sources.joined(separator: ", ")) }
            }
            note(about)
        }
    }

    private func trendChart(_ metric: HealthDetails.Metric, format: @escaping (Double) -> String) -> some View {
        Chart {
            ForEach(metric.days, id: \.daysAgo) { day in
                BarMark(x: .value("Day", -day.daysAgo), y: .value("Value", day.value), width: .ratio(0.6))
                    .foregroundStyle(day.daysAgo == 0
                                     ? (metric.flagged ? MyoTheme.Colors.ochre : MyoTheme.Colors.coachAmber)
                                     : MyoTheme.Colors.ink.opacity(0.18))
                    .cornerRadius(2)
            }
            if let usual = metric.usual {
                RuleMark(y: .value("Usual", usual))
                    .foregroundStyle(MyoTheme.Colors.ink.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXAxis {
            AxisMarks(values: [-(HealthDetails.trendDays - 1), 0]) { mark in
                AxisValueLabel {
                    if let v = mark.as(Int.self) { Text(v == 0 ? "Today" : "\(-v) days ago") }
                }
            }
        }
        .chartYAxis(.hidden)
        .frame(height: 72)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Last \(metric.days.count) days: " + metric.days.map { format($0.value) }.joined(separator: ", "))
    }

    private var emptyCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "Recovery")
            note("Nothing from Health yet. Resting heart rate, HRV and sleep come from an Apple Watch worn overnight, or from Whoop, Oura or Garmin syncing to Health. If you've got one, check Health → Sharing → Apps → MYO allows them.")
        }
    }

    private var recoveryOffCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "Recovery")
            note("Let Coach read resting heart rate, HRV and sleep from Health to see them here, each against your own usual.")
            Button("Turn on recovery reads") {
                Task {
                    await health.enableRecovery()
                    await load(force: true)
                }
            }
            .font(.body.weight(.semibold))
            .tint(MyoTheme.Colors.ink)
        }
    }

    // MARK: - Sources

    private var sourcesCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "Connected")
            MyoValueRow(label: "Apple Health") {
                value(health.recoveryEnabled ? "Reading recovery" : (health.enabled ? "Saving workouts" : "Off"))
            }
            MyoValueRow(label: "Heart rate strap") { value(strap.pairedName ?? "None paired") }
            if let live = liveSample {
                MyoValueRow(label: "Streaming now") { value(Self.deviceName(live.source, strap: strap.pairedName)) }
            }
        }
    }

    // MARK: - Bits

    private func value(_ text: String) -> some View {
        Text(text)
            .font(.body.monospacedDigit())
            .foregroundStyle(MyoColor.Text.secondary.color)
            .multilineTextAlignment(.trailing)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(MyoColor.Text.tertiary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func deviceName(_ source: HeartSample.Source, strap: String?) -> String {
        switch source {
        case .watch: return "Apple Watch"
        case .strap: return strap ?? "Heart strap"
        case .airpods: return "AirPods"
        }
    }

    static func zoneName(_ zone: Int) -> String {
        switch zone {
        case 1: return "easy"
        case 2: return "steady"
        case 3: return "moderate"
        case 4: return "hard"
        default: return "max"
        }
    }

    static func trendWords(_ trend: HeartSample.Trend) -> String {
        switch trend {
        case .rising: return "Rising"
        case .steady: return "Steady"
        case .falling: return "Falling"
        }
    }
}
