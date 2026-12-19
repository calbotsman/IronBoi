import simd

/// What the coach holds while it demonstrates a lift. It grows out of the
/// body when the demonstration starts and melts back in when it ends — the
/// same soft material, so it reads as MYO making the thing it needs.
enum Gear: Equatable {
    case none
    /// One in each hand.
    case dumbbells
    /// One in each hand, held like a hammer (palms facing in, thumbs up):
    /// the handles point up and down instead of across, which is the whole
    /// difference between a hammer curl and a regular curl.
    case hammerDumbbells
    /// One held in both hands: goblet squat, overhead extension.
    case dumbbell
    case barbell
    /// One in each hand, or one between them when the hands meet.
    case kettlebell
    /// A lat-pulldown bar on a cable.
    case cableBar
    /// A fixed bar; the body rises to it.
    case pullupBar

    /// From the exercise's name ("DB", "KB", "Barbell", "Goblet"…), else
    /// what the lift usually means in a gym.
    static func match(_ name: String, lift: Lift) -> Gear {
        if let named = named(name, lift: lift) { return named }
        switch lift {
        case .squat: return .barbell
        case .lunge: return .none
        case .hinge, .benchPress, .skullCrusher: return .barbell
        case .overheadPress: return name.lowercased().contains("shoulder press") ? .dumbbells : .barbell
        case .lateralRaise, .curl: return .dumbbells
        case .tricepExtension: return .dumbbell
        case .swing: return .kettlebell
        case .pullDown: return .cableBar
        case .pushups, .plank, .authored: return .none
        }
    }

    /// What the name says is held, if it says.
    static func named(_ name: String, lift: Lift) -> Gear? {
        let n = " " + name.lowercased().replacingOccurrences(of: "-", with: " ") + " "
        func has(_ words: String...) -> Bool { words.contains { n.contains($0) } }
        // No band to draw: empty hands, not a dumbbell or a barbell.
        if has("bodyweight", "body weight", "air squat", " band ", "banded", "resistance band") { return Gear.none }
        if has("kettlebell", " kb ") { return .kettlebell }
        if has("goblet") { return .dumbbell }
        // Hammer / neutral grip: only means the grip on a curl ("hammer
        // strength" is a machine brand, not a grip).
        if lift == .curl, has("hammer", "neutral grip", "neutral-grip") { return .hammerDumbbells }
        if has("dumbbell", " db ", "arnold", "hammer") {
            return lift == .tricepExtension ? .dumbbell : .dumbbells
        }
        if has("barbell", " bb ", " ez ", "zercher") { return .barbell }
        if has("pull up", "pullup", "chin up", "chinup") { return .pullupBar }
        return nil
    }
}

/// One piece of equipment geometry in the orb's joint space. The shader
/// reads 8 floats per shape: kind, a.x, a.y, b.x, b.y, r, angle, depth.
struct GearShape {
    enum Kind: Float {
        /// A stadium from `a` to `b`, radius `r` (a == b is a disc).
        case capsule = 0
        /// A rounded box centred on `a`, half-size `b`, corner `r`, turned by `angle`.
        case box = 1
        /// The upper half of a ring centred on `a`, radius `b.x`, thickness `r`.
        case handle = 2
    }

    var kind: Kind
    var a: SIMD2<Float>
    var b: SIMD2<Float>
    var r: Float
    var angle: Float = 0
    /// Where it sits against the body, front to back.
    var depth: Depth = .held

    enum Depth: Float {
        /// In front of everything, hands included — the near plate of a bar seen end-on.
        case front = 2
        /// In front of the body, behind the fingers wrapped round it.
        case held = 1
        /// Between the legs: behind the near leg (and the hands), in front of
        /// everything else — a kettlebell at the bottom of a swing.
        case between = 0.5
        /// Behind the body — the bench, the cable.
        case behind = -1
    }

    /// Grown out of `anchor`: at 0 it's a point inside the hand, at 1 full size.
    func grown(from anchor: SIMD2<Float>, by g: Float) -> GearShape {
        var out = self
        out.a = anchor + (a - anchor) * g
        switch kind {
        case .capsule: out.b = anchor + (b - anchor) * g
        case .box, .handle: out.b = b * g
        }
        out.r = r * g
        return out
    }

    func scaled(_ s: Float) -> GearShape {
        var out = self
        out.a *= s
        out.b *= s
        out.r *= s
        return out
    }

    var floats: [Float] { [kind.rawValue, a.x, a.y, b.x, b.y, r, angle, depth.rawValue] }

    // MARK: - Equipment

    /// Everything held and stood on for this pose, each piece grown `g` of
    /// the way out of the hand (or the back, for the bench) it comes from.
    static func build(gear: Gear, bench: Bool, benchAngle: Float = 0, seat: Bool = false, sideOn: Bool, joints: [Joint], grow g: Float) -> [GearShape] {
        let left = SIMD2(joints[5].x, joints[5].y), right = SIMD2(joints[8].x, joints[8].y)
        let middle = (left + right) / 2
        var out: [GearShape] = []

        switch gear {
        case .none:
            break
        case .dumbbells:
            for hand in [left, right] {
                out += dumbbell(at: hand, axis: SIMD2(1, 0)).map { $0.grown(from: hand, by: g) }
            }
        case .hammerDumbbells:
            for hand in [left, right] {
                out += dumbbell(at: hand, axis: SIMD2(0, 1)).map { $0.grown(from: hand, by: g) }
            }
        case .dumbbell:
            out += dumbbell(at: middle, axis: SIMD2(0, 1)).map { $0.grown(from: middle, by: g) }
        case .barbell:
            if sideOn {
                // End-on: what you see is the plate.
                out.append(GearShape(kind: .capsule, a: middle, b: middle, r: 0.125, depth: .front)
                    .grown(from: middle, by: g))
            } else {
                out += barbell(left, right).map { $0.grown(from: middle, by: g) }
            }
        case .kettlebell:
            let hands = simd_distance(left, right) < 0.12 ? [middle] : [left, right]
            // The bell carries on along the forearm, so it swings with the
            // arms instead of dangling; low and side-on it passes between
            // the legs.
            let elbow = (SIMD2(joints[4].x, joints[4].y) + SIMD2(joints[7].x, joints[7].y)) / 2
            // Forearm pointing straight at you (the top of a curl): it has
            // no on-screen direction, so the bell sits up, not on its side.
            let along = simd_distance(elbow, middle) > 0.05 ? direction(elbow, middle) : SIMD2<Float>(0, 1)
            let low = sideOn && middle.y < joints[2].y
            for hand in hands {
                out += kettlebell(at: hand, along: along, depth: low ? .between : .held)
                    .map { $0.grown(from: hand, by: g) }
            }
        case .cableBar, .pullupBar:
            let axis = direction(left, right)
            let reach: Float = gear == .pullupBar ? 0.62 : 0.16
            let ends = (left - axis * reach, right + axis * reach)
            out.append(GearShape(kind: .capsule, a: ends.0, b: ends.1, r: 0.016).grown(from: middle, by: g))
            if gear == .cableBar {
                // The cable runs up off the top of the screen.
                out.append(GearShape(kind: .capsule, a: middle, b: middle + SIMD2(0, 3), r: 0.006, depth: .behind)
                    .grown(from: middle, by: g))
            }
        }

        if seat {
            // Front-on: a pad under the hips, wider than them, on two legs.
            // Grows down out of the hips like the bench does.
            let hips = SIMD2(joints[2].x, joints[2].y)
            // Wider than the knees so both ends show; its legs stand
            // outside the feet.
            let pad = SIMD2(hips.x, hips.y - 0.13)
            out += [
                GearShape(kind: .box, a: pad, b: SIMD2(0.44, 0.032), r: 0.025, depth: .behind),
                GearShape(kind: .capsule, a: SIMD2(pad.x - 0.38, pad.y), b: SIMD2(pad.x - 0.38, -0.48), r: 0.022, depth: .behind),
                GearShape(kind: .capsule, a: SIMD2(pad.x + 0.38, pad.y), b: SIMD2(pad.x + 0.38, -0.48), r: 0.022, depth: .behind),
            ].map { $0.grown(from: hips, by: g) }
        }
        if bench {
            // Grows down out of the back it's under. An incline tips the pad
            // about the hips (the body is tipped the same way by the pose);
            // the legs stay vertical and the head-end one gets taller.
            let back = SIMD2<Float>(-0.16, -0.22)
            let hips = SIMD2<Float>(0.12, -0.15)
            func tipped(_ p: SIMD2<Float>) -> SIMD2<Float> {
                let c = cos(benchAngle), sn = sin(benchAngle)
                let d = p - hips
                return hips + SIMD2(d.x * c - d.y * sn, d.x * sn + d.y * c)
            }
            let padCentre = tipped(SIMD2(-0.16, -0.315))
            let headLeg = tipped(SIMD2(-0.42, -0.33))
            let footLeg = tipped(SIMD2(0.10, -0.33))
            out += [
                GearShape(kind: .box, a: padCentre, b: SIMD2(0.36, 0.032), r: 0.025, angle: benchAngle, depth: .behind),
                GearShape(kind: .capsule, a: headLeg, b: SIMD2(headLeg.x, -0.48), r: 0.022, depth: .behind),
                GearShape(kind: .capsule, a: footLeg, b: SIMD2(footLeg.x, -0.48), r: 0.022, depth: .behind),
            ].map { $0.grown(from: tipped(back), by: g) }
        }
        return out
    }

    private static func direction(_ from: SIMD2<Float>, _ to: SIMD2<Float>) -> SIMD2<Float> {
        let d = to - from
        let length = simd_length(d)
        return length > 0.05 ? d / length : SIMD2(1, 0)
    }

    /// The icon everyone reads: a short handle with a head at each end.
    private static func dumbbell(at hand: SIMD2<Float>, axis: SIMD2<Float>) -> [GearShape] {
        // Wider than the hand, so the heads stand clear of the fist.
        let half: Float = 0.145
        let angle = atan2(axis.y, axis.x)
        return [
            GearShape(kind: .capsule, a: hand - axis * half, b: hand + axis * half, r: 0.017),
            GearShape(kind: .box, a: hand - axis * half, b: SIMD2(0.036, 0.08), r: 0.02, angle: angle),
            GearShape(kind: .box, a: hand + axis * half, b: SIMD2(0.036, 0.08), r: 0.02, angle: angle),
        ]
    }

    /// Face-on: a long bar through both hands with a big and a small plate
    /// at each end. It tilts if one hand runs ahead of the other.
    private static func barbell(_ left: SIMD2<Float>, _ right: SIMD2<Float>) -> [GearShape] {
        let axis = direction(left, right)
        let middle = (left + right) / 2
        let angle = atan2(axis.y, axis.x)
        var out = [GearShape(kind: .capsule, a: middle - axis * 0.64, b: middle + axis * 0.64, r: 0.015)]
        for side: Float in [-1, 1] {
            out.append(GearShape(kind: .box, a: middle + axis * (0.50 * side), b: SIMD2(0.028, 0.13), r: 0.02, angle: angle))
            out.append(GearShape(kind: .box, a: middle + axis * (0.555 * side), b: SIMD2(0.02, 0.09), r: 0.015, angle: angle))
        }
        return out
    }

    /// A round bell under its handle, hanging along `along` (down, at rest).
    private static func kettlebell(at hand: SIMD2<Float>, along: SIMD2<Float>, depth: Depth) -> [GearShape] {
        // The handle's arch faces back toward the hand.
        let angle = atan2(-along.y, -along.x) - .pi / 2
        let bell = hand + along * 0.16
        var handle = GearShape(kind: .handle, a: hand + along * 0.06, b: SIMD2(0.07, 0), r: 0.018, angle: angle)
        handle.depth = depth
        return [handle, GearShape(kind: .capsule, a: bell, b: bell, r: 0.105, depth: depth)]
    }
}
