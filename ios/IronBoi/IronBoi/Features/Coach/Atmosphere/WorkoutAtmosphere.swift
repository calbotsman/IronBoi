import QuartzCore
import SwiftUI

/// The paper's weather during a workout: colour and grain that follow your
/// effort (Atmosphere.metal). Sits between the paper and everything else;
/// draws nothing outside a workout, so the rest of the app costs nothing.
struct WorkoutAtmosphere: View {
    var active: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(CoachColor.storageKey) private var coachHex = CoachColor.defaultHex

    /// 20 fps is plenty: effort moves over seconds and the fastest grain
    /// re-seeds at 10 Hz, so twice that shows every grain step. It covers
    /// the whole screen for the whole workout, so every frame saved is
    /// battery. Under Reduce Motion the grain is still, so once a second is
    /// enough for the colour.
    private static let frameInterval: TimeInterval = 1.0 / 20

    @ObservedObject private var screen = ScreenCover.shared

    var body: some View {
        ZStack {
            if active {
                TimelineView(.animation(minimumInterval: reduceMotion ? 1 : Self.frameInterval, paused: screen.covered)) { timeline in
                    GeometryReader { geo in
                        Rectangle()
                            .fill(Color.white)
                            .colorEffect(ShaderLibrary.workoutAtmosphere(
                                .float2(geo.size),
                                // Wrapped so float precision holds over a long session.
                                .float(reduceMotion ? 0 : Float(timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600))),
                                .float(EffortSignal.shared.current()),
                                .color(MyoTheme.Colors.cream),
                                .color(Color(hex: coachHex)),
                                .color(MyoTheme.Colors.ink),
                                .float(PaperStore.shared.paper.isDark ? 1 : 0)
                            ))
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 1.6), value: active)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}


/// The phone is in a pocket or face down on the bench during a workout.
/// iOS turns the screen off then (the proximity sensor, as in a call), and
/// the full-screen animations pause: nobody can see them, and they were the
/// biggest steady cost of a workout. The mic, counting and the coach's
/// voice carry on; the moment the phone comes out, the screen and the
/// animations are back. Only on during a workout.
final class ScreenCover: ObservableObject {
    static let shared = ScreenCover()
    @Published private(set) var covered = false
    private var observer: NSObjectProtocol?

    func watch(_ on: Bool) {
        let device = UIDevice.current
        guard device.isProximityMonitoringEnabled != on else { return }
        device.isProximityMonitoringEnabled = on
        if on, observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: UIDevice.proximityStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.covered = UIDevice.current.proximityState
            }
        } else if !on {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            covered = false
        }
    }
}
