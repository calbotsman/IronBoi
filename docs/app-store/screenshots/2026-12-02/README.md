# MYO App Store screenshots, 2026-12-02

Gate: Zara (studio art director) passed the set on 2026-12-03 after one
revision round (frames 1, 2, 5 and 6 recaptured, 5 and 6 reworded).

Six designed iPhone 6.9" frames (`frames/`, 1320 × 2868), three Apple Watch
captures (`raw/watch/`, 416 × 496, Series 11 46mm) and the raw iPhone captures
they are built from (`raw/iphone/`). Every screen is a real state of the
shipping app, captured on a simulator from the Debug build of
`claude/audit-integration` (main plus the open 1.0 pull requests).

## Value props, in order

The first two frames do the selling in search.

| # | Value prop | Headline | Supporting line | App state |
|---|---|---|---|---|
| 1 | You talk, it counts | Count out loud. Coach keeps count. | A strength coach you talk to, mid-set. | Bench Press set 1 of 5, listening, "3 of 5" counted from speech |
| 2 | It adjusts when you say so | Change the weight by saying it. | "Bump it to 195." Set, and said back. | Coach line "Bench Press: 195 pounds total.", card at 195 lb |
| 3 | Plan changes with reasons | Every change comes with a reason. | Sore shoulder? It swaps the press and says why. | Coach-suggests card: overhead press swapped for landmine press, with the reason |
| 4 | It remembers you, you control it | See what it remembers. | Remove anything. Its guesses wait for your OK. | Memory screen: one guess to keep or discard, two remembered facts with Remove |
| 5 | Heart rate paces your rest (Watch) | Know when you've recovered. | Live heart rate from Apple Watch, between sets. | Rest timer, stats pill reads "Recovered" |
| 6 | Plays nice with your music | Your music, never lowered. | Captions mode: Coach answers on screen. | In-workout Sound sheet, Coach talks off (captions only) |

Watch: `01-workout` (heart rate, zone, set), `02-rest-heart-rate` (rest ring),
`03-coach-caption` (the coach's line on the wrist). Watch screenshots go in
as captured; Apple shows them without a frame.

`raw/iphone/07-history.png` is a spare; the art director killed it as a swap
(its numbers don't match the rest of the set).

## Re-render

Edit the words in `layout/frames.json` (or swap a file in `raw/iphone/`) and run,
from the repo root:

    node docs/app-store/screenshots/2026-12-02/layout/render.mjs        # all
    node docs/app-store/screenshots/2026-12-02/layout/render.mjs 01-voice

It needs Google Chrome (set `CHROME=` to use another path) and no npm
packages. The look lives in `layout/frame.css`: paper `#FCF4E8`, ink
`#1A1410`, mono labels; amber only inside the capture.

## Re-capture

Debug build, iPhone 17 Pro Max simulator, status bar set with
`xcrun simctl status_bar <udid> override --time 9:41 --batteryState discharging --batteryLevel 100 --cellularBars 4 --wifiBars 3`.
Launch with `xcrun simctl launch <udid> com.thecombinationrule.ironboi -coachSpeaksReplies NO -liveVoiceBeta NO`
and these environment variables (prefix each with `SIMCTL_CHILD_`). The coach
stays silent the whole time (captions mode).

| Frame | Environment |
|---|---|
| 1, 2 | `MYO_PREVIEW=1 MYO_NO_MIC=1 MYO_HR_SIM=calm MYO_START_DAY=Wed MYO_FAKE_SPEECH="<22 × ~> bump it to 195 \| ~ ~ ~ ~ ~ ~ one ~ two ~ three ~ four"` (needs mic and speech permission granted on the simulator) |
| 3 | `MYO_PREVIEW=1 MYO_NO_MIC=1 MYO_DEMO_PROPOSAL=1` |
| 4 | `MYO_PREVIEW=1 MYO_NO_MIC=1 MYO_SCREEN=memory` |
| 5 | As frames 1 and 2 but `MYO_HR_SIM=follow` and the second utterance `~ ~ ~ ~ ~ ~ one ~ two ~ three ~ four ~ five ~ done`; "Recovered" shows about 45 s into the rest |
| 6 | `MYO_PREVIEW=1 MYO_NO_MIC=1 MYO_HR_SIM=calm MYO_START_DAY=Wed MYO_SCREEN=sound MYO_SCREEN_AFTER=70` |
| Watch | `MYO_WATCH_DEMO=lift` or `=rest`, `MYO_WATCH_PAGE=2` for the coach page; capture within 10 s of launch |

`MYO_START_DAY`, `MYO_SCREEN` and `MYO_SCREEN_AFTER` are DEBUG-only switches
added for these captures (simulator taps can't be scripted); they run the
same code the Start button and the profile links run. `~` in
`MYO_FAKE_SPEECH` is a 3-second silence (the warm-up runs about a minute).
