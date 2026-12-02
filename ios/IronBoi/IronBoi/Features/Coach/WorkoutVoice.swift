import Foundation

/// What you say mid-workout that the phone handles itself, instantly,
/// without a round trip to the coach: counting reps out loud and calling a
/// set done. Weight is WeightLoad.request (Models/WeightLoad.swift).
enum WorkoutVoice {
    // MARK: - Counting

    static let numberWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
        "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13,
        "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18,
        "nineteen": 19, "twenty": 20,
    ]
    /// What the recognizer hears when you count: "to" for two, "for" for four…
    /// Only accepted when it's the next number in the count.
    static let soundAlikes: [String: Int] = [
        "won": 1, "wan": 1, "to": 2, "too": 2, "tu": 2, "tree": 3, "free": 3, "for": 4, "fore": 4,
        "fife": 5, "sex": 6, "sick": 6, "ate": 8, "nein": 9, "tin": 10, "tan": 10,
        // "Six." "Hey." "10." — every bare "Hey" in the 2026-12-02 log sat
        // where the eight belonged.
        "hey": 8,
    ]

    /// How far you've counted: the longest run 1, 2, 3… in what you said,
    /// tolerating one missed word. "One two three five" is 5; "I did three
    /// sets" is 0 because it doesn't start at one.
    /// `from`: the count already reached before this transcript began — real
    /// counting spans pauses, and the recognizer restarts between them.
    static func repCount(in transcript: String, from start: Int = 0) -> Int {
        // "It was 2 sets at 10 reps", "50 pounds": describing, not counting.
        let words = tokens(transcript)
        let numbers = words.compactMap { Int($0) ?? numberWords[$0] }
        let runsOn = zip(numbers, numbers.dropFirst()).contains { $1 == $0 + 1 }
        if !runsOn, words.contains(where: { $0.range(of: #"^(sets?|reps?|pounds?|lbs?|kilos?|kg|kgs)$"#, options: .regularExpression) != nil }) {
            return start
        }
        // Every number-ish word, in order, with whether it was a clear
        // number or only sounds like one ("to", "for").
        let heard: [(value: Int, soundAlike: Bool)] = expanded(tokens(transcript), after: start).compactMap { token in
            if let value = Int(token) ?? numberWords[token] { return (value, false) }
            if let value = soundAlikes[token] { return (value, true) }
            return nil
        }
        var count = start
        for (i, number) in heard.enumerated() {
            let ahead = number.value - count
            guard ahead > 0 else { continue }
            // The next number, clear or sound-alike: always.
            if ahead == 1 { count = number.value; continue }
            // The recogniser drops words. A clear number a little ahead
            // resyncs the count ("…six, [seven lost], eight" lands on
            // eight), and a count can start on two or three when "one" was
            // lost. A sound-alike may only skip one.
            let limit = number.soundAlike ? 2 : 3
            if count == 0 ? (!number.soundAlike && number.value <= 3) : ahead <= limit {
                count = number.value
                continue
            }
            // Two numbers in a row are proof you're counting, however many
            // were missed before them: "two … [three, four, five lost] …
            // six, seven" lands on seven.
            if number.value <= 30, i + 1 < heard.count, heard[i + 1].value == number.value + 1,
               !(number.soundAlike && heard[i + 1].soundAlike) {
                count = number.value
            }
        }
        return count
    }

    /// Nothing but numbers (and counting filler): mid-workout this is a
    /// count, even one that couldn't be followed, and never a message.
    static func isOnlyNumbers(_ transcript: String) -> Bool {
        let words = tokens(transcript)
        guard !words.isEmpty else { return false }
        let filler: Set<String> = ["and", "uh", "um", "okay", "ok", "come", "on", "more", "rep", "reps"]
        return words.allSatisfy { Int($0) != nil || numberWords[$0] != nil || soundAlikes[$0] != nil || filler.contains($0) }
            && words.contains { Int($0) != nil || numberWords[$0] != nil }
    }

    /// The number a transcript of nothing but numbers ends on ("Four." → 4,
    /// "Hey. four." → 4, "Six. Seven" → 7), for picking up a count whose
    /// start was missed (SetCount.swift, CountPickup). Nil for anything with
    /// other words in it, and for numbers past 30: nobody counts reps there,
    /// and "45" is a weight.
    static func bareNumber(_ transcript: String) -> Int? {
        guard isOnlyNumbers(transcript) else { return nil }
        let last = tokens(transcript).last { Int($0) != nil || numberWords[$0] != nil }
        guard let value = last.flatMap({ Int($0) ?? numberWords[$0] }), (1...30).contains(value) else { return nil }
        return value
    }

    /// "Can I do these seated?", "let me do it kneeling", "switch to
    /// standing": a change of position for the lift you're on.
    static func stanceRequest(_ transcript: String) -> ExerciseMotion.Stance? {
        let t = normalized(transcript)
        guard t.range(of: #"\b(not|don't|never)\b"#, options: .regularExpression) == nil,
              t.range(of: #"\b(can i|could i|can we|should i|let me|let's|lets|i'll|i will|i want to|i wanna|i'm gonna|i am going to|switch|change|go|do (it|this|these|them|those|this one|the rest)|instead|rather)\b"#,
                      options: .regularExpression) != nil,
              t.range(of: #"\b(seated|sitting|kneeling|on my knees|standing|stand up)\b"#, options: .regularExpression) != nil
        else { return nil }
        return ExerciseMotion.Stance.named(in: t)
    }

    /// The same lift in another position: "Dumbbell Shoulder Press" →
    /// "Seated Dumbbell Shoulder Press"; "Seated Curl" → "Standing Curl".
    static func variant(of name: String, _ stance: ExerciseMotion.Stance) -> String {
        let bare = name.replacingOccurrences(
            of: #"(?i)\b(seated|sitting|standing|half[- ]?kneeling|tall[- ]?kneeling|kneeling)\b\s*"#,
            with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        switch stance {
        case .seated: return "Seated \(bare)"
        case .kneeling: return "Kneeling \(bare)"
        case .standing: return "Standing \(bare)"
        }
    }

    /// "Done", "that's the set", "finished" — the set is over at whatever count.
    static func saysSetDone(_ transcript: String) -> Bool {
        let t = normalized(transcript)
        // "sat down", "shut down", "set down", "said done" are what the
        // recogniser makes of "set done" in a gym.
        return t.range(of: #"\b(done|finished|that's it|that is it|set complete|that's the set|got it|last one|sat down|shut down|set down|said done|said that|sit down|sets done|set's done|that's done|all done)\b"#,
                       options: .regularExpression) != nil
    }

    /// Mid-workout, worth the coach's attention without "MYO" first. The mic
    /// hears the gym: "E", "Hey", "What? Two.", "There she is." went to the
    /// coach and set off a loop of "did you mean…?" (2026-10-15). Fragments
    /// and stray words are dropped; a real question, a yes or no to the
    /// coach's question, or something about the workout gets through.
    static func worthSendingMidWorkout(_ transcript: String, justAsked: Bool) -> Bool {
        let words = tokens(transcript)
        let filler: Set<String> = ["uh", "um", "umm", "ah", "oh", "e", "a", "an", "the", "and", "so", "like", "what",
                                   "hey", "yo", "nah", "bon", "dam", "damn", "huh", "hmm", "mm", "okay", "ok", "wow", "man"]
        let meaningful = words.filter { !filler.contains($0) && Int($0) == nil && numberWords[$0] == nil }
        let t = normalized(transcript)
        func says(_ pattern: String) -> Bool { t.range(of: pattern, options: .regularExpression) != nil }
        if justAsked, says(#"^\W*(yes|yeah|yep|yup|no|nope|sure|correct|right|exactly|that's right)\b"#) { return true }
        let aboutWorkout = says(#"\b(heavy|heavier|light|lighter|weight|pounds?|lbs?|kilos?|reps?|sets?|hurts?|hurting|pain|sore|tired|form|next|skip|swap|done|finish|knee|back|shoulder|elbow|wrist|hip|ankle|neck|rest|break|water|easier|harder|instead|change|demo|show)\b"#)
        // A short question about the workout gets through on one real word:
        // "Weight?", "What now?", "How heavy?" were dropped for having only
        // one, and nothing answered.
        // A workout word alone ("Back.", "Next.") is too often the room or the
        // music, so it needs to be asked ("Weight?"); a question word leading
        // ("What now", "How heavy") is enough on its own.
        if meaningful.count == 1,
           says(#"^\W*(what|how|which|should)\b"#) || (aboutWorkout && transcript.contains("?")) {
            return true
        }
        guard meaningful.count >= 2 else { return false }
        if justAsked || aboutWorkout { return true }
        return meaningful.count >= 3 && (isQuestionOrRequest(transcript) || words.count >= 6)
    }

    /// "Never mind", "forget it", "scratch that": taking back what was just
    /// said. Only worth hearing while Coach is still working on that.
    static func takesBack(_ transcript: String) -> Bool {
        let words = tokens(transcript)
        guard (1...5).contains(words.count) else { return false }
        return normalized(transcript).range(
            of: #"^\W*((oh|ah|actually|no|sorry|okay|ok)\W+)*(never ?mind|forget (it|that|about it|about that)|scratch that|cancel that|ignore that|disregard that)\b"#,
            options: .regularExpression) != nil
    }

    /// "What?", "Sorry, what the fuck?", "huh?", "say again": Coach said
    /// something and it wasn't caught. Only means that right after Coach
    /// has spoken; the caller checks.
    static func asksWhat(_ transcript: String) -> Bool {
        let words = tokens(transcript)
        guard (1...5).contains(words.count) else { return false }
        return normalized(transcript).range(
            of: #"^\W*((sorry|wait|hold on|huh|um|uh)\W+)*(what( the \w+| was that| did you say| now)?|huh|pardon|come again|say (that |it )?again|excuse me)\W*$"#,
            options: .regularExpression) != nil
    }

    /// Dropped mid-workout, but it sounded like it was said to the coach: a
    /// short question or request. Worth a caption saying it wasn't taken.
    static func soundsMeantForCoach(_ transcript: String) -> Bool {
        let words = tokens(transcript)
        guard (1...8).contains(words.count), !isOnlyNumbers(transcript) else { return false }
        return transcript.contains("?") || isQuestionOrRequest(transcript)
    }

    /// Mid-count, something that isn't a number and isn't "done": a question
    /// or a request Coach should act on, rather than a pause to ignore.
    static func isQuestionOrRequest(_ transcript: String) -> Bool {
        let t = normalized(transcript)
        if transcript.contains("?") { return true }
        return t.range(of: #"\b(show me|how do|how many|how much|how heavy|how long|how far|how hard|which|what|what's|when|why|can you|could you|can i|should i|do i|am i|is it|is that|is this|explain|again|swap|skip|add|change|remind|tell me|myo)\b"#,
                       options: .regularExpression) != nil
    }

    /// True when what you said was only counting (and maybe "done") — so
    /// it shouldn't also be sent to the coach as a message.
    static func isOnlyCounting(_ transcript: String) -> Bool {
        let words = tokens(transcript)
        guard !words.isEmpty else { return false }
        let filler: Set<String> = ["and", "done", "finished", "set", "that's", "it", "last", "the", "got", "rep", "reps", "okay", "ok"]
        let counted = words.filter { Int($0) != nil || numberWords[$0] != nil || soundAlikes[$0] != nil || filler.contains($0) }
        return Double(counted.count) / Double(words.count) >= 0.8 && repCount(in: transcript) > 0
    }

    /// Mostly numbers (and a little filler) — someone counting, not a
    /// sentence that happens to contain "12". Doesn't need to start at one:
    /// a count resumes mid-way after a pause. Judged on the LAST few words
    /// (`tail`), so "okay, let's go — one, two, three" still counts: the
    /// recogniser keeps everything since the mic last restarted, and one
    /// leading phrase must not poison a whole set.
    /// `running`: a count is already going. Then one stray word between
    /// numbers ("seven, oh god, eight") can't stall it: the last word being a
    /// number, or half the tail, is enough.
    static func looksLikeCounting(_ transcript: String, tail: Int = 4, running: Bool = false) -> Bool {
        let words = Array(tokens(transcript).suffix(tail))
        guard !words.isEmpty else { return false }
        if running, let last = words.last, isNumberWord(last) { return true }
        let filler: Set<String> = ["and", "done", "finished", "set", "that's", "it", "last", "the", "got", "rep", "reps",
                                   "okay", "ok", "uh", "um", "come", "on", "more"]
        let counted = words.filter { Int($0) != nil || numberWords[$0] != nil || soundAlikes[$0] != nil || filler.contains($0) }
        return Double(counted.count) / Double(words.count) >= (running ? 0.5 : 0.75)
    }

    /// A word that means "stop and listen to me" when Coach is talking and
    /// you're mid-workout: the next number of your count (so Coach saying
    /// "eight" can never cut itself off unless you're on seven), or a set
    /// being called done once a count is running.
    static func cutsIn(_ transcript: String, repCount: Int, countBase: Int) -> Bool {
        if repCount > 0, saysSetDone(transcript) { return true }
        return looksLikeCounting(transcript, running: repCount > 0)
            && self.repCount(in: transcript, from: countBase) > repCount
    }

    /// A lift done one side at a time, counted to the target on each side:
    /// "single-arm row", "Bulgarian split squat", "side plank" (the
    /// `unilateral` flag in ExerciseKnowledge, else the name).
    static func isEachSide(_ name: String) -> Bool {
        ExerciseKnowledge.isUnilateral(name)
    }

    /// The same for a lift in today's workout, where "10 reps each side"
    /// can turn it on.
    static func isEachSide(_ exercise: ActiveWorkoutExercise) -> Bool {
        exercise.eachSide ?? isEachSide(exercise.name)
    }

    enum Side: String, Equatable {
        case left, right
        var other: Side { self == .left ? .right : .left }
    }

    /// One side of a set is over: "left side done", "done with the left",
    /// "switching sides", "other side", "right side now", "on to the left
    /// arm". `finished` is the side just done when it can be told.
    struct SideSwitch: Equatable {
        let finished: Side?
    }

    /// Both sides of a set from the two counts: `first` and `second` in
    /// the order done, `firstName` the first side if it was said (else
    /// taken as the left). The set's reps are the fewer. A second side
    /// under 3 reps was never really counted: only the first is logged.
    static func sides(first: Int, second: Int, firstName: Side?) -> (left: Int?, right: Int?, reps: Int) {
        guard second >= 3 else {
            return firstName == .right ? (nil, first, first) : (first, nil, first)
        }
        let (left, right) = firstName == .right ? (second, first) : (first, second)
        return (left, right, min(first, second))
    }

    /// Sides said instead of counted: "10 left, 9 right", "right 8 left
    /// 10", "10 each side", "8 per leg".
    static func sideReps(in transcript: String) -> (left: Int, right: Int)? {
        let t = normalized(transcript)
        let n = #"(\d+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty)"#
        func value(_ s: String) -> Int? { Int(s) ?? numberWords[s] }
        func groups(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
            return (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: t).map { String(t[$0]) } }
        }
        let side = #"(?: reps?)?(?: on| with)?(?: the| my)? (left|right)\b"#
        if let g = groups(n + side + #".*?\b"# + n + side), g.count == 4, g[1] != g[3],
           let a = value(g[0]), let b = value(g[2]) {
            return g[1] == "left" ? (a, b) : (b, a)
        }
        let sideFirst = #"\b(left|right)(?: side| arm| leg)?,? "# + n
        if let g = groups(sideFirst + #".*?"# + sideFirst), g.count == 4, g[0] != g[2],
           let a = value(g[1]), let b = value(g[3]) {
            return g[0] == "left" ? (a, b) : (b, a)
        }
        if let g = groups(n + #"(?: reps?)? (?:each|per|a|on each) (?:side|leg|arm)\b"#), let a = value(g[0]) {
            return (a, a)
        }
        return nil
    }

    static func sideSwitch(in transcript: String) -> SideSwitch? {
        let t = normalized(transcript)
        func side(_ pattern: String) -> Side? {
            guard let range = t.range(of: pattern, options: .regularExpression) else { return nil }
            return t[range].contains("left") ? .left : t[range].contains("right") ? .right : nil
        }
        let limb = #"(?: side| arm| leg| hand)?"#
        if let done = side(#"\b(left|right)"# + limb + #"(?: is| was|'s)? (?:done|finished|complete|over)\b"#)
            ?? side(#"\b(?:done with|finished|finished with|that's) (?:the |my )?(left|right)\b"#) {
            return SideSwitch(finished: done)
        }
        if let next = side(#"\b(?:now|on to|onto|switch(?:ing)? to|swap(?:ping)? to|start(?:ing)?(?: on| with)?|over to|go to|going to) (?:the |my )?(left|right)\b"#)
            ?? side(#"\b(left|right)"# + limb + #" now\b"#) {
            return SideSwitch(finished: next.other)
        }
        if t.range(of: #"\b(?:switch(?:ing)?|swap(?:ping)?|chang(?:e|ing)) (?:sides|arms|legs|hands)\b|\bother (?:side|arm|leg|hand)\b|\bnext side\b"#,
                   options: .regularExpression) != nil {
            return SideSwitch(finished: nil)
        }
        return nil
    }

    /// Is this word a number or something that sounds like one.
    static func isNumberWord(_ word: String) -> Bool {
        Int(word) != nil || numberWords[word] != nil || soundAlikes[word] != nil
    }

    // MARK: - Sets without counting

    struct SetsLogged: Equatable {
        /// How many sets; nil means every set left on this exercise.
        let sets: Int?
        /// Reps per set if you said ("set done, eight reps"), else the target.
        let reps: Int?
    }

    /// "Set done", "finished that set", "two sets done", "did three sets of
    /// eight", "all sets done" — for when you didn't count out loud. Needs
    /// the word "set", so a bare "done" (finishing the workout?) isn't one.
    static func setsLogged(in transcript: String) -> SetsLogged? {
        let t = heardAsSetDone(normalized(transcript))
        func says(_ pattern: String) -> Bool { t.range(of: pattern, options: .regularExpression) != nil }
        // "How many sets did I do?", "two sets left" — questions and counts
        // of what's to come aren't logging anything.
        if transcript.contains("?") || says(#"^(how|what|which|when|is|are|should|can|did i|do i)\b"#)
            || says(#"\b(left|to go|remaining|how many)\b"#) && !says(#"\b(all|every)( the| my)? remaining\b"#) {
            return nil
        }
        guard says(#"\bsets?\b"#),
              says(#"\b(done|finished|finish|complete|completed|did|that's|got|knocked out|logged|was|were)\b"#) else { return nil }
        let reps = number(before: #"\s*(reps?|times)\b"#, in: t) ?? number(after: #"\bsets? of\s+"#, in: t)
        if says(#"\b(all|every|remaining)( the| my| of my| of the)? sets\b"#) || says(#"\ball done\b"#) {
            return SetsLogged(sets: nil, reps: reps)
        }
        let sets = number(before: #"\s+sets\b"#, in: t) ?? 1
        guard (1...10).contains(sets) else { return nil }
        return SetsLogged(sets: sets, reps: reps.flatMap { (1...100).contains($0) ? $0 : nil })
    }

    /// The number (digits or a word) right before `suffix`.
    private static func number(before suffix: String, in t: String) -> Int? {
        guard let range = t.range(of: #"(\d+|[a-z]+)"# + suffix, options: .regularExpression) else { return nil }
        let word = t[range].split(separator: " ").first.map(String.init) ?? ""
        return Int(word) ?? numberWords[word] ?? (word == "a" || word == "one" ? 1 : nil)
    }

    /// The number (digits or a word) right after `prefix`.
    private static func number(after prefix: String, in t: String) -> Int? {
        guard let range = t.range(of: prefix + #"(\d+|[a-z]+)"#, options: .regularExpression) else { return nil }
        let word = t[range].split(separator: " ").last.map(String.init) ?? ""
        return Int(word) ?? numberWords[word]
    }

    /// What the recogniser makes of "set done" in a gym — "said done",
    /// "sat down", "parents come, said done" — read back as "set done", so
    /// a set logs without counting. Only the phrase on its own (or at the
    /// end of what you said) is rewritten; "I sat down on the bench" isn't.
    static func heardAsSetDone(_ t: String) -> String {
        t.replacingOccurrences(
            of: #"\b(said|sat|sit|shut|set|sets|said that|cette|that)\s+(done|down|dun|don)\s*[.!]?\s*$"#,
            with: "set done", options: .regularExpression)
    }


    // MARK: - Helpers

    private static func normalized(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            // The recogniser writes "50 pound" as "£50": a weight, not money.
            .replacingOccurrences(of: #"£\s*(\d+(\.\d+)?)(\s*pounds?)?"#, with: "$1 pounds", options: .regularExpression)
    }

    /// "I did it with 50", "that was 50 pounds": about sets already done.
    static func isPastTense(_ transcript: String) -> Bool {
        normalized(transcript).range(of: #"\b(did|was|were|used|went|lifted|had|been)\b"#, options: .regularExpression) != nil
    }

    private static func tokens(_ text: String) -> [String] {
        normalized(text)
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
    }

    /// The recognizer sometimes runs a count together ("12" for "one two",
    /// "345"): split a digit string into single digits when that continues
    /// the count.
    private static func expanded(_ tokens: [String], after start: Int) -> [String] {
        var out: [String] = []
        var expected = start + 1
        for token in tokens {
            // The recogniser glues a fast count into one number: "12456" for
            // 1, 2, [3 lost], 4, 5, 6, or "8910" for 8, 9, 10. Split it back
            // into rising reps, allowing one missed number between them.
            // Not when the number as said is the next rep or just past it:
            // "13" after ten is thirteen, not "1, 3".
            let literal = Int(token).map { $0 >= expected && $0 <= expected + 2 } ?? false
            if !literal, token.count > 1, token.allSatisfy(\.isNumber), let run = splitCount(token, expected: expected) {
                out.append(contentsOf: run.map(String.init))
                expected = (run.last ?? 0) + 1
                continue
            }
            out.append(token)
            if let value = Int(token) ?? numberWords[token] { expected = value + 1 }
        }
        return out
    }

    /// "12456" → [1, 2, 4, 5, 6]; "8910" → [8, 9, 10]. Each rep is the last
    /// one plus 1 (or plus 2: one lost), up to 30. Nil if it doesn't read as
    /// a count starting at `expected` (or at 1, a fresh set).
    static func splitCount(_ token: String, expected: Int) -> [Int]? {
        let chars = Array(token)
        func walk(_ index: Int, _ last: Int, _ acc: [Int]) -> [Int]? {
            if index == chars.count { return acc }
            for width in [1, 2] where index + width <= chars.count {
                guard let value = Int(String(chars[index..<index + width])), String(value).count == width else { continue }
                let step = value - last
                guard value <= 30, step == 1 || step == 2 else { continue }
                if let done = walk(index + width, value, acc + [value]) { return done }
            }
            return nil
        }
        for start in Set([expected, 1]) {
            let width = String(start).count
            guard chars.count > width, String(chars.prefix(width)) == String(start),
                  let run = walk(width, start, [start]), run.count >= 2 else { continue }
            // Two numbers with one missing between them is a guess too far:
            // "13" is thirteen, not "1, [2 lost], 3". (A set of 13 was
            // logged as 3 reps on 2026-12-02.)
            if run.count == 2, run[1] != run[0] + 1 { continue }
            return run
        }
        return nil
    }
}
