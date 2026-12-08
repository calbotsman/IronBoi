# MYO 1.0 — App Store submission kit

Paste-ready text for App Store Connect, plus the answers Apple asks for.
Everything here matches what the app does in build 76 and what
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
> • Saves to Apple Health. Every finished workout lands in Health.
> • Strength first, with cardio, mobility and timed holds when you want them.
>
> MYO is for adults 18+. It is not medical advice: if something hurts, it will tell you to see a clinician.

**Keywords** (100 max, comma-separated, no spaces after commas):
`strength,workout,coach,voice,personal trainer,gym,lifting,rep counter,apple watch,heart rate,fitness`

**Support URL:** `https://iron-boi.vercel.app/support.html`

**Marketing URL:** optional

**Privacy Policy URL:** `https://iron-boi.vercel.app/privacy-policy.html`

**Copyright:** `2026 The Combination Rule LLC`

**Screenshots:** 6.9" iPhone (required): onboarding, coach mid-set with rep count, workout card, captions + sound sheet, recovery offer, history. Plus Apple Watch screenshots (workout page, heart rate page).

---

## 2. App Privacy (the "nutrition label")

Tracking: **No.** MYO does not track users across other companies' apps or websites.

For each type below: **Collected = Yes, Linked to user = Yes, Used for tracking = No, Purpose = App Functionality** (only).

| App Store Connect type | What it is in MYO |
|---|---|
| Contact Info → **Name** | From Sign in with Apple, if shared |
| Contact Info → **Email Address** | From Sign in with Apple (may be a relay address) |
| Identifiers → **User ID** | Firebase account ID |
| Health & Fitness → **Health** | Live heart rate saved with mid-workout coach messages; recovery summary (resting HR, HRV, sleep) sent to the coach, not stored |
| Health & Fitness → **Fitness** | Workouts, sets, reps, weights |
| User Content → **Audio Data** | Live voice streams your mic to OpenAI or Google while a live conversation is open; not stored |
| User Content → **Other User Content** | Coach conversation, memory facts, daily checks |
| Usage Data → **Product Interaction** | Daily message/token counters for per-user spend caps |

Not collected: location, contacts, photos, browsing, purchases, financial info, sensitive info beyond the above, diagnostics, advertising data.

Social ("Train with friends") ships switched off. If it's turned on before submission, add: Contact Info → Name (first name shown to friends) is already covered above; nothing else new.

---

## 3. Age rating

Answer the questionnaire honestly. The result will likely be 13+ (AI-generated chat, medical/health information: infrequent/mild). MYO's own policy is **18+**, so pick the **18+** rating rather than the computed lower one, so the store matches the policy (section 8).

- Unrestricted web access: No
- User-generated content shared with other users: No (social is off; if on, only first name + trained-today + streak)
- AI chatbot / generated content: Yes
- Medical or treatment information: Infrequent/Mild (health screen, injury triage that refers to a clinician)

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
> Live voice streams microphone audio directly to OpenAI's Realtime API (or Google's Gemini Live) while a conversation is open, disclosed in the privacy policy and switchable under You → Your coach.
>
> Apple Watch: starting a workout on iPhone opens MYO on a paired Watch for live heart rate.
>
> MYO is not a medical device and says so; the health screen refers users to a clinician when needed.

**Contact:** Josh Long, support@thecombinationrule.com

---

## 5. Still to do before pressing Submit

Done: privacy policy and support page hosted; Anonymous + Apple sign-in on in prod; backend deployed; account deletion revokes Apple tokens (build 76).

1. **Sign in with Apple key in Firebase** (prod). Without it the Apple token revoke on account deletion fails (deletion still works). Apple Developer → Keys → + → Sign in with Apple (primary App ID `com.thecombinationrule.ironboi`) → download the .p8. Then Firebase console → ironboi-prod → Authentication → Sign-in method → Apple → OAuth code flow: Team ID, Key ID, paste the .p8.
2. **Full device run on build 76** against prod: onboarding → workout → Health saved → live voice → delete a throwaway account.
3. **Screenshots** (iPhone 6.9" + Watch).
4. **Seller name.** An Individual account publishes as Josh Long. Converting the account to The Combination Rule LLC (needs the D-U-N-S) changes it for every app; it doesn't block submitting now.
5. In App Store Connect, choose build 76 for version 1.0 and submit.

---

## 6. Version 1.1 — MYO Pro subscription (build 77)

1.0 shipped free with no in-app purchases. 1.1 (build 77) adds one
auto-renewable subscription. Pricing decided 2026-12-02: everyone gets the
full coach free for 7 days, then $4.99/month or $39.99/year.

**The free week is MYO's own, not an App Store introductory offer.** It
needs no card and starts the first time 1.1 runs on the device: install day
for new users, the 1.1 update day for anyone already on 1.0 (not their
signup date). So **do not add an introductory offer** to either product in
App Store Connect, or new users would get 14 days. After the week, starting
a workout opens the paywall; everything else (plan, history, chat, You)
stays open. Code: `ios/IronBoi/IronBoi/Services/SubscriptionStore.swift`,
`Features/Paywall/PaywallView.swift`.

### Before creating the products

1. **Paid Apps agreement** (Business → Agreements) signed, with banking and
   tax forms done. Products can't be sold, or even tested in sandbox/TestFlight,
   until it's Active.
2. Optional, can wait: App Store Server Notifications v2 URL, for when the
   backend starts checking entitlements. Purchases already carry an
   `appAccountToken` derived from the Firebase uid
   (`SubscriptionStore.appAccountToken`).

### Subscription group

| Field | Value |
|---|---|
| Reference name | `MYO Pro` |
| Group display name (en-US) | `MYO Pro` |

### Products

| Field | Yearly | Monthly |
|---|---|---|
| Reference name | `MYO Pro Yearly` | `MYO Pro Monthly` |
| Product ID | `com.thecombinationrule.ironboi.pro.yearly` | `com.thecombinationrule.ironboi.pro.monthly` |
| Duration | 1 year | 1 month |
| Price (USA base, let Apple set the rest) | $39.99 | $4.99 |
| Level in group | 1 (higher) | 2 |
| Family Sharing | Off | Off |
| Display name (en-US, 35 max) | `MYO Pro Yearly` | `MYO Pro Monthly` |
| Description (en-US, 55 max) | `Your voice coach, plan and memory, all year.` | `Your voice coach, plan and memory, month to month.` |
| Introductory offer | None (see above) | None |

The product IDs must match `MYOProducts` in code exactly; a typo means the
paywall shows "Couldn't reach the App Store". `ios/IronBoi/IronBoi/StoreKit/MYO.storekit`
mirrors these for local testing; keep them in step.

### Review information for each product

- **Review screenshot** (required per product, at least 640×920): the paywall
  with both plans showing. Simulator, iPhone 6.9":
  `MYO_PREVIEW=1 MYO_NO_MIC=1 MYO_TRIAL_DAYS_LEFT=0`, run the `IronBoi`
  scheme from Xcode (it uses `MYO.storekit`); the paywall opens at launch.
  The same screenshot can serve both products.
- **Review notes:**
  > MYO Pro unlocks starting workouts after a 7-day free week (MYO's own, no
  > card needed; it starts the first time this version runs). To reach the
  > paywall without waiting a week: You (profile icon, top right) →
  > Membership → See plans. Restore purchases, Terms of Use (Apple's standard
  > EULA) and Privacy Policy are on the paywall.

### App-level changes for 1.1

- **App Review notes:** add the paragraph above.
- **Description:** add a last line:
  > MYO is free for your first 7 days. After that, MYO Pro is $4.99 a month or $39.99 a year, auto-renewing until you cancel in your App Store settings. Terms of Use: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/ · Privacy: https://iron-boi.vercel.app/privacy-policy.html
- **License agreement:** leave as Apple's standard EULA (that's what the
  paywall's Terms link opens). If a custom EULA is ever added, change
  `PaywallView.termsURL` too.
- **In-App Purchases and Subscriptions** section of the 1.1 version page: add
  both products so they're reviewed with the build. (First subscription:
  they must be submitted together with a new app version.)
- **App Privacy:** purchase history is handled by Apple; MYO stores no
  payment data. "Purchases" only needs declaring once the backend records
  subscription status against the account.
- Screenshots: optional 7th iPhone screenshot of the paywall.

### Test before submitting 1.1

1. Xcode → `IronBoiStoreTests` scheme → Test: loads both plans, buys,
   expires, restores against `MYO.storekit` (no App Store needed). Run these
   **from Xcode**: on iOS 26.0–26.5 simulators, `xcodebuild test` from the
   command line never loads the .storekit file (storekitd: "not installed for
   development"; Apple says fixed in 26.6), so those four tests skip there.
   Headless alternative: `MYO_SAMPLE_PLANS=1` (DEBUG) shows sample prices and
   a pretend purchase, enough to walk paywall → Subscribe → gate open.
   `docs/launch/paywall-1.1.png` is the paywall from such a run.
2. Xcode run with `MYO_TRIAL_DAYS_LEFT=0`: Start → paywall → Subscribe →
   workout starts. Debug → StoreKit → Manage Transactions to refund/expire.
3. After the Paid Apps agreement and products exist: TestFlight build 77 with
   a sandbox account; check Restore on a second device.
