# MYO 1.0 — App Store submission kit

Paste-ready text for App Store Connect, plus the answers Apple asks for.
Everything here matches what the app does in the build cut after these changes (the first one after 76) and what
`legal/privacy-policy.md` says. If one changes, change the other.

---

## 1. Listing

**Name** (30 max): `MYO`

**Subtitle** (30 max): `Your voice strength coach`

**Category:** Health & Fitness (secondary: Lifestyle)

**Promotional text** (170 max):
> A coach in your ear. Talk to MYO mid-set: it counts your reps, adjusts the weight, swaps a move, and keeps your music playing.

**Description:**
> MYO is a strength coach you talk to.
>
> Tell it what you've got today: the time, the equipment, the knee that's acting up. It builds the session and coaches you through it out loud, set by set.
>
> • Talk mid-set. Count your reps out loud and MYO keeps count. "Going up to 40." "10 each arm." "Swap this." "I'm going for a run instead." It understands and adjusts.
> • Plays nice with your music. Coach talks over your playlist, or switch to captions and keep the music untouched.
> • Apple Watch. Start on your phone and MYO opens on your wrist. Live heart rate paces your rest: the coach tells you when you're actually recovered.
> • Reads your recovery. With your permission, MYO looks at resting heart rate, HRV and sleep in Apple Health (including what Oura, Whoop or Garmin sync there) and offers a lighter day when you need one.
> • Remembers you. Injuries, preferences, how you like to be talked to. You can see and delete everything it remembers.
> • Saves to Apple Health. With your permission, finished workouts are saved to Health.
> • Strength first, with cardio, mobility and timed holds when you want them.
>
> MYO is for adults 18+. It is not medical advice: if something hurts, it will tell you to see a clinician.
>
> Free for 7 days. After that MYO needs a subscription: $4.99 a month or $39.99 a year, auto-renewing; cancel any time in your Apple Account settings.
>
> Terms of use: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/
> Privacy policy: https://iron-boi.vercel.app/privacy-policy.html

**Keywords** (100 max, comma-separated, no spaces after commas):
`strength,workout,coach,voice,personal trainer,gym,lifting,rep counter,apple watch,heart rate,fitness`

**Support URL:** `https://iron-boi.vercel.app/support.html`

**Marketing URL:** optional

**Privacy Policy URL:** `https://iron-boi.vercel.app/privacy-policy.html`

**Copyright:** `2026 The Combination Rule LLC`

**Screenshots:** `docs/app-store/screenshots/2026-12-02/`. Upload `frames/01` to `06` (6.9" iPhone, 1320×2868, in that order) and `raw/watch/01` to `03` (Apple Watch). The README there has the headline per frame and how to re-render.

---

## 2. App Privacy (the "nutrition label")

Tracking: **No.** MYO does not track users across other companies' apps or websites.

For each type below: **Collected = Yes, Linked to user = Yes, Used for tracking = No, Purpose = App Functionality**. Fitness and Other Data also get **Analytics**: a daily job counts sign-ups and returning users from workouts and profiles to tell whether MYO is working.

| App Store Connect type | What it is in MYO |
|---|---|
| Contact Info → **Name** | From Sign in with Apple, if shared |
| Contact Info → **Email Address** | From Sign in with Apple (may be a relay address) |
| Identifiers → **User ID** | Firebase account ID |
| Health & Fitness → **Health** | Health-screen answers from setup (conditions such as heart, blood pressure, diabetes, pregnancy; symptoms; doctor's clearance), injuries or limitations, height and weight; live heart rate saved with mid-workout coach messages; recovery summary (resting HR, HRV, sleep) sent to the coach, not stored |
| Health & Fitness → **Fitness** | Workouts, sets, reps, weights |
| User Content → **Audio Data** | Live voice streams your mic to OpenAI or Google while a live conversation is open; not stored |
| User Content → **Other User Content** | Coach conversation, memory facts, daily checks |
| **Sensitive Info** | The health screen asks about pregnancy and a baby in the last year; Apple lists pregnancy and childbirth information under Sensitive Info |
| **Other Data** | Age, sex or gender, goals, equipment, schedule (profile) |
| Usage Data → **Product Interaction** | Daily message/token counters for per-user spend caps |
| Purchases → **Purchase History** | Subscription status from the App Store: product, expiry, Apple's transaction id, refund flag |

Not collected: location, contacts, photos, browsing, financial info (Apple takes the payment; MYO never sees card details), diagnostics, advertising data.

The app's `PrivacyInfo.xcprivacy` lists the same types (Sensitive Info, Other Data and Product Interaction were added after build 76).

Social ("Train with friends") ships switched off. If it's turned on before submission, add: Contact Info → Name (first name shown to friends) is already covered above; nothing else new.

---

## 3. Age rating

Answer the questionnaire honestly. The result will likely be 13+ (AI-generated chat, medical/health information: infrequent/mild). MYO's own policy is **18+**, so pick the **18+** rating rather than the computed lower one, so the store matches the policy (section 8).

- Unrestricted web access: No
- User-generated content shared with other users: No (social is off; if on, only first name + trained-today + streak)
- AI chatbot / generated content: Yes
- Medical or treatment information: Infrequent/Mild (health screen, injury triage that refers to a clinician)
- Health or wellness topics: Yes

The app itself only accepts ages 18 to 90 in setup, which matches the 18+ rating.

---

## 4. App Review information

**Sign-in:** Sign in with Apple. No demo account needed; reviewers can use their own Apple ID.

**Notes for the reviewer:**
> MYO is a voice-first strength coach. After Sign in with Apple, a short onboarding (goals, equipment, schedule, a 4-question health screen, age/height/weight) builds a weekly plan.
>
> To try the core feature: tap "Start my workout", then talk. Count reps out loud ("one, two, three…") or say things like "going up to 30 pounds", "swap this", or "set done".
>
> Permissions are asked only when used: Microphone and Speech Recognition (talking to the coach), Apple Health (optional, off by default: save workouts; read resting heart rate/HRV/sleep for recovery), Notifications (optional training reminders).
>
> The coach is AI. Typed and dictated messages, with the user's profile and training history, go to Google's Gemini model through OpenRouter. Live voice streams microphone audio and the same coaching context directly to OpenAI's Realtime API (or Google's Gemini Live) while a conversation is open. Right after sign-in, before anything is sent, a consent screen names these providers and what they receive; declining signs the user out. Both are also named in the privacy policy (sections 2, 3 and 11), which is linked from the sign-in screen and from Account; live voice is switchable under You → Your coach.
>
> Subscription: every account gets the full app free for 7 days from first sign-in, with no purchase needed. After that a paywall offers MYO Monthly and MYO Yearly (auto-renewing, one subscription group). The paywall shows the price and period, that it renews, Restore purchases, and links to the terms (Apple's standard EULA) and the privacy policy. To see the paywall without waiting, open Account → See plans. Sign out and Delete account are on the paywall too.
>
> Account deletion: profile icon on the coach screen → Account → Delete account…. It deletes the data and the sign-in record, and revokes the Sign in with Apple token.
>
> Apple Watch: starting a workout on iPhone opens MYO on a paired Watch for live heart rate.
>
> Background modes: audio, because the coach speaks and listens with the phone locked during a workout; Bluetooth, because an optional heart-rate chest strap (You → Heart rate strap) keeps sending heart rate with the screen off.
>
> MYO is not a medical device and says so; the health screen refers users to a clinician when needed.

**Contact:** Josh Long, support@thecombinationrule.com

---

## 5a. Subscription (in-app purchase)

MYO is free for 7 days from first sign-in, then needs a subscription. The app tracks the free week itself (no Apple introductory offer), so nobody is asked to pay or enter anything until it ends.

**Create in App Store Connect → Subscriptions** (one group, e.g. "MYO"):

| Reference name | Product ID | Period | Price (US) |
|---|---|---|---|
| MYO Yearly | `com.thecombinationrule.ironboi.sub.yearly` | 1 year | $39.99 |
| MYO Monthly | `com.thecombinationrule.ironboi.sub.monthly` | 1 month | $4.99 |

The product IDs must match exactly; the app and the backend both look for these two. Put Yearly above Monthly in the group. Each needs a display name, a description and a review screenshot of the paywall. Attach both to version 1.0 when submitting.

**Also needed**
- Paid Apps agreement, tax and banking active in App Store Connect (Business), or the products never load.
- **License agreement:** MYO uses Apple's standard EULA. The paywall links to it; also add the line "Terms of use: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/" to the App Store description.
- Small Business Program (15% instead of 30%), if not already enrolled.
- Backend: set `MYO_APP_APPLE_ID` to the app's numeric Apple ID (App Information → Apple ID) so live purchases can be verified, and set `MYO_BILLING_ENFORCED=true` **before submitting for review** (both lines are in `functions/.env.ironboi-prod`, commented out). No earlier build is public, so nobody is locked out, and the reviewer has to be able to reach the paywall. With either missing nothing is blocked.
- Billing Grace Period in App Store Connect: leave it off for now; the backend ends access a day after the paid period ends.

**Not built yet (fine for 1.0, worth doing after)**
- App Store Server Notifications: today the backend learns about renewals and refunds when the app next opens, not the moment they happen.

## 5b. Spend safety (do these before launch)

The owner pays the AI bills. The backend now has per-account caps, daily ceilings across all accounts and a pause switch, but the last line of defence is at the providers:

1. **Hard monthly limits at the providers**: a budget limit on the OpenAI project, a credit limit on the OpenRouter key, and a quota on the Text-to-Speech API in Google Cloud. Budget alerts alone don't stop spend.
2. **Turn off Anonymous sign-in** in the Firebase console for ironboi-prod (the shipped app never uses it).
3. **App Check**: finish `docs/operations/appcheck-enable-runbook.md` and set `IRONBOI_ENFORCE_APP_CHECK=true`.
4. **The pause switch**: in Firestore, `ops/paidCalls` with `enabled: false` stops every paid call within a minute, no deploy. The same doc takes `maxCoachTurnsPerDay`, `maxLiveMintsPerDay` and `maxTtsCharsPerDay` (defaults 5,000 / 300 / 1,500,000 across all users).
5. Live voice is the expensive part: each account gets 12 new sessions and 16 handovers a day. A session's length is not measured by the backend, so the provider limit in step 1 matters most.

---

## 5. Still to do before pressing Submit

Done: privacy policy and support page hosted; Anonymous + Apple sign-in on in prod; backend deployed; account deletion revokes Apple tokens (build 76).

1. **Sign in with Apple key in Firebase** (prod). Without it the Apple token revoke on account deletion fails (deletion still works). Apple Developer → Keys → + → Sign in with Apple (primary App ID `com.thecombinationrule.ironboi`) → download the .p8. Then Firebase console → ironboi-prod → Authentication → Sign-in method → Apple → OAuth code flow: Team ID, Key ID, paste the .p8.
2. **New build and backend deploy.** After build 76 the app gained the AI consent screen, privacy policy and support links, and the fuller privacy manifest; the `deleteAccount` function now also deletes the sign-in record. Cut a new build, deploy functions to prod, and use that build below.
3. **Full device run on the new build** against prod: onboarding → workout → Health saved → live voice → delete a throwaway account.
4. **Screenshots:** set ready in `docs/app-store/screenshots/2026-12-02/` (six iPhone frames, three Watch). Upload them; the paywall review screenshot for the subscriptions is still to take (from Xcode, so the StoreKit prices load).
5. **Spend safety** (section 5b): provider limits, Anonymous sign-in off, App Check on.
5a. **Deploy the privacy policy and support page** (they publish from `public/` when this merges) and check the live pages show the subscription text.
5b. **Subscription products** (section 5a): create the two products, finish the Paid Apps agreement, set the two backend settings, and buy once with a sandbox tester on the device run.
6. **Seller name.** An Individual account publishes as Josh Long. Converting the account to The Combination Rule LLC (needs the D-U-N-S) changes it for every app; it doesn't block submitting now.
7. In App Store Connect, choose the new build (not 76) for version 1.0 and submit.
