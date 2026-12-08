# MYO Privacy Policy

**Effective date:** 2026-12-02
**Last updated:** 2026-12-02

This is the privacy policy for **MYO** ("MYO," "we," "us"), an AI fitness coaching app for iOS made by The Combination Rule LLC (bundle identifier `com.thecombinationrule.ironboi`).

If you have questions about this policy or your data, contact us at **support@thecombinationrule.com**.

---

## 1. The short version

- We collect only the data we need to coach you. No advertising, no data brokers, no cross-app tracking.
- Your data lives in your own private corner of Google Firebase. Other users cannot read it. The one exception is opt-in, and is not switched on in this version of MYO: if **Train with friends** becomes available and you turn it on, friends you invite see your first name, whether you trained today (yes or no) and your weekly streak — nothing else.
- You can delete your account and all your data from the app at any time: tap the profile icon on the coach screen, scroll to **Account**, then **Delete account…**. Two small records stay behind; section 6 says what they are.
- We do not sell your data to anyone.
- MYO's coach is run by AI models from other companies. What you say or type, plus the profile, training history and health details the coach needs, is sent to Google, OpenRouter and (for live voice set to OpenAI) OpenAI to write and speak each reply. Section 11 lists them and what each receives.
- We will tell you within 60 days if a security incident affects your data (FTC Health Breach Notification Rule).

The rest of this document spells out the details.

---

## 2. What we collect

| Category | Source | Why |
|---|---|---|
| **Email address and name** | Apple Sign In (only if you share them) | Identify your account so the coach is talking to *you* and only you |
| **User ID (Firebase Auth UID)** | Apple Sign In | Tie all your data together server-side |
| **Workouts and daily checks** | You enter them in the app | Show your history, let the coach see what you've actually done |
| **Profile**: age, sex or gender, height and weight (optional), goals, training experience, equipment, schedule, running habits, injuries or limitations, dietary notes, exercises you dislike, and the name you want to be called | You answer during setup, tell the coach, or edit it under **You** | Build your plan and let the coach talk to you about your own body, kit and week. It is saved with your account and sent to the coach model with your messages (section 3). |
| **Health screen answers** | A short health screen during setup: how active you are now; whether any of these apply (heart condition, high blood pressure, diabetes, kidney or lung condition, pregnancy, a baby in the last year, surgery in the last year, osteoporosis, glaucoma, fall risk); whether you get symptoms such as chest pain or dizziness when active; whether anything hurts; and whether a doctor has cleared you to exercise | Decide whether to hold your plan until a doctor clears you, and keep your sessions safe. The answers are saved with your profile and turned into plain safety notes (for example "High blood pressure: no breath-holding or straining"), which are sent to the coach model with your messages so it respects them. This is health information you choose to give us; it is used only to coach you. |
| **Coach conversation history** | You chat with the coach | Let the coach maintain context across sessions. Each message also records whether you spoke or typed it, and any style preference you set in conversation ("be brief", "be quiet", "calm", "hype me up"), so the coach answers the way you asked. |
| **Memory facts** (e.g., "prefers morning sessions") | Either you tell the coach, or the coach infers them from a chat | Personalize advice. When you tell the coach something worth remembering (an injury, your schedule, equipment you have), it saves it and uses it in later replies. You can see and remove every saved fact in the app under **You → What Coach remembers**, or tell the coach "forget that". Facts the coach infers on its own, rather than from something you said, are marked "proposed" and aren't used until you keep them; unreviewed ones lapse after 14 days. |
| **Voice audio** | You talk to the coach: either a voice conversation (the microphone stays open from when you start it until you end it) or dictating a single message | Convert speech to text using Apple's speech recognition — on your iPhone when it supports on-device recognition, otherwise on Apple's servers under Apple's privacy policy. **The audio itself is never sent to our servers** — only the transcribed text. We do not keep audio. The one exception is live voice, below, which is on unless you turn it off. |
| **Live voice audio (on by default)** | You talk to the coach with **You → Your coach → Live voice** on (it is on by default; turn it off there) | Lets the coach listen and answer in real time. While a live conversation is open, your microphone audio streams **directly from your iPhone to the live voice service** — **OpenAI's Realtime API** or **Google's Gemini Live API**, whichever the app is set to use (You → Your coach → Voice engine) — without passing through our servers, and that service returns the coach's spoken reply. So the live coach knows you, that service also receives the same coaching context a typed message carries: your profile, health-screen notes, plan, recent workouts, saved memory facts and recent conversation. It also sends back a text transcript of both sides, which we save in your coach conversation like any other message. We do not record or keep the audio. During a workout, rep counting stays on your phone and the audio stream pauses while you count. Turn the switch off and nothing is streamed. |
| **Coach's spoken replies** | The coach reads its replies aloud in a voice conversation | The **text of each spoken reply** (the coach's words, which can include what you asked about) is sent to a text-to-speech service to produce the audio you hear: Google Cloud Text-to-Speech, or — with live voice on, so the app's own lines sound like the live coach — Google's Gemini speech model or OpenAI's speech API. Google Cloud's data-processing terms (https://cloud.google.com/terms/data-processing-addendum), which do not allow Google to use it to train models. |
| **Train with friends (not switched on in this version of MYO; when it is, off unless you turn it on)** | You answer yes to "Train with friends?" or turn it on in **You → Friends**, then invite a friend by link or code and they accept | Friends you have connected with see **only** three things: your first name, whether you trained today (yes or no — not when), and your weekly streak. Never your workouts, weights, body measurements, injuries, health data or conversations. To work out "today" we store the date of your last workout, which only you and our servers can read. The coach may mention, at most once a day, that a friend trained today. We keep a record of your consent. **Leave** on one friend ends that connection for both of you; you both stop seeing each other's three things. Turning Train with friends off ends every connection and deletes your first name, last-workout date and streak from the feature. |
| **Apple Health: recovery (off unless you turn it on)** | Apple Health, with **You → Training → Coach reads recovery** on and your permission in the Health sheet: resting heart rate, heart rate variability (HRV) and sleep, including what an Apple Watch, Oura, Whoop or Garmin syncs into Health. Nothing else is read for this. | Your iPhone compares the last 24 hours with your own previous four weeks and sends **only a short summary** (today's resting heart rate, HRV and hours asleep, your four-week usual for each, and whether today looks low) with your coach messages and when a live voice conversation starts. It goes to the coach model that writes the reply — Google's Gemini via OpenRouter for typed/spoken messages, OpenAI's Realtime API or Google's Gemini Live API for live voice — so the coach can offer a lighter session on a low day. **We do not store it:** it is deleted from the message as soon as the reply is written, and is never saved to your history or memory. Raw Health samples never leave your phone. Turn the switch off (or remove MYO's access in the Health app) and nothing is read. |
| **Apple Health: workouts and live heart rate** | Apple Health, with **You → Training → Save workouts to Apple Health** on; a paired Apple Watch, AirPods or heart-rate strap during a workout | Finished workouts are **saved to** Health: the time and type, plus the heart rate and active energy measured during the workout when an Apple Watch or your iPhone's own workout session recorded them. Active energy is read only to show it to you and save it with the workout. During a workout, your current heart rate is read live so the coach can pace your rests; the latest reading is attached to the coach messages you send mid-workout and saved with that message. |
| **Subscription status** | The App Store, when you subscribe, restore a purchase or open the app | After a 7-day free period MYO needs a paid subscription. Apple takes the payment; **we never see your card or billing details**. Your iPhone shows our servers the App Store's signed record of your subscription, and we keep the product (monthly or yearly), its expiry date, Apple's transaction identifier and whether it was refunded, and whether it was a real or a test purchase, plus the date your free period started, so the coach works while you're subscribed. Separately we keep a free-period record (section 5) so the free period is given once per Apple Account. **Start over** does not reset your subscription or your free period. |
| **Usage counters** | App activity (number of messages, token counts per day) | Enforce per-user daily caps so one account can't run up an enormous bill or be abused. |
| **Audit log** | Server-side, every consent change, memory write, health-ingest, and spend-cap hit | Internal records of what changed and when. The actual content of what changed is never logged — only a one-way hash. |

We do NOT currently collect:
- **Any other Apple Health data** — steps, body weight, and anything not listed above are not read. Each Health data type is only read after you allow it in iOS's Health permission sheet.
- **Location** — we don't ask for it and don't use it.
- **Contacts, photos, or anything else outside our own app's data**.

Two things stay on your phone and never reach us: a workout you have started but not finished is cached on the device until you finish or discard it; and a voice log (what the microphone heard as text, and what the coach did with it) that helps fix voice problems. The voice log is kept small (the oldest lines are dropped as it grows), leaves your phone only if you choose **Share voice log** and send it somewhere yourself, and is erased when you sign out, start over or delete your account. Like other app files, it is included in your own iPhone backup if you use one. Exercise "watch" links open YouTube in your browser, where Google's privacy policy applies; we don't send YouTube anything about you.

---

## 3. How we use your data

- **To run the coaching feature.** Every chat turn sends what you wrote plus your profile, recent workouts, and confirmed memory facts to a third-party large language model so it can produce a reply. Your profile includes your health-screen notes and any injuries or limitations you have told us about. Today that request goes through OpenRouter, which forwards it to Google's Gemini model; depending on how we have the service set, it may go straight to Google's Gemini API instead. Neither is permitted to use your content to train their models.
- **To adjust today's session to your recovery (only if you turn it on).** A summary of your resting heart rate, HRV and sleep from Apple Health goes with your coach messages so the coach can offer a lighter session on a low day. It is used for that reply and then deleted; it never changes your plan unless you say yes.
- **To talk in real time (live voice).** On by default, and you can turn it off: while a live conversation is open your voice streams from your iPhone straight to OpenAI's Realtime API or Google's Gemini Live API (whichever the app is set to use), together with the coaching context described in section 2, and the transcript is saved to your conversation. What you say in a live conversation is also checked by the text model for signs of an emergency.
- **To speak replies aloud.** In a voice conversation, the text of each coach reply is sent to Google Cloud Text-to-Speech — or, with live voice on, to Google's Gemini speech model or OpenAI's speech API — which returns the audio. If the voice service is unavailable or you reach the daily voice limit, your iPhone's built-in voice reads the reply instead and nothing leaves the device.
- **To train with friends (not in this version of MYO; only if you turn it on).** When you finish a workout we update what your connected friends can see: your first name, whether you trained today (yes or no), and your weekly streak. We store the date of your last workout to work this out; friends never see the date. The coach can see the same three things about friends who also turned it on, and may mention one of them at most once a day ("Sam trained today, your turn"). Nothing about bodies, weights, injuries or health is ever shared.
- **To save your progress.** Workouts, daily checks, and your custom plan are stored so you can see them across devices and sessions.
- **To enforce safety limits.** Per-user daily caps on messages, model tokens, and spoken-reply characters prevent abuse. Hitting a cap is recorded in your audit log.
- **To tell whether MYO is working.** Once a day we count, across all users, things like how many people finished a first workout or trained twice in a week. The result is totals only, with no names or account IDs, and nothing new is collected to make it. Training-day reminders, if you turn them on, are scheduled on your iPhone; nothing about them is sent to us.
- **To respond if something goes wrong.** Errors are logged with your account ID so we can debug; no chat content or personal data appears in error logs.

We do **not** use your data:
- to train AI models
- to sell to advertisers, data brokers, or affiliates
- to profile you for cross-app tracking
- to target you with ads

---

## 4. Where your data lives

Backend infrastructure is **Google Firebase** (Firestore database, Cloud Functions, Firebase Auth, Firebase App Check). Servers are in the **us-central1** region in the United States.

If you are outside the United States, your data will be transferred to and processed in the U.S. We rely on Standard Contractual Clauses (SCCs) and Google's terms of service to cover those transfers.

---

## 5. How long we keep it

| Category | Retention |
|---|---|
| Account, profile and health-screen answers, workouts, daily checks, coach history, confirmed memory | Until you delete your account (or wipe it with **Start over**, which keeps your sign-in, your subscription record and your daily usage counters). We do not delete inactive accounts automatically today; if that changes, we will email you first. |
| **Proposed memory facts** (coach-inferred, not yet confirmed) | 14 days from creation. After that they are no longer shown or used, and they are erased with the rest of your account. |
| Audit log entries | As long as the rest of your account; deleted with it. |
| Server error logs (account ID and error codes, no content) | Up to 90 days. |
| **Free-period record** | A scrambled copy (a one-way SHA-256 hash) of the identifier Apple gives us when you sign in, and the date your free period began. Nothing else. It is made when your free period starts and **stays after you delete your account**, so the free period is given once per Apple Account. We cannot work your identifier, name or email out of it, and it is not linked to any of your deleted data. But if you sign in to MYO again with the same Apple Account, it lets us see that the free period was already used. We keep it for as long as MYO offers a free period. |
| Deletion tombstone (`{ userId, deletedAt, requestedBy }`) | 7 years, for our records that a deletion request was processed. It holds your old MYO account ID (a random string that no longer opens any account), the date, and who asked. Never the deleted content itself. |

---

## 6. How to delete your data

Two paths:

1. **In-app.** Open the app → tap the profile icon on the coach screen → scroll to **Account** → **Delete account…** → confirm twice. We then:
   - Wipe everything under `users/{your_uid}/` (profile, memory, workouts, daily checks, coach history, audit log)
   - Revoke all your sign-in sessions so any other devices can't keep using your account
   - Write a tombstone at `deletedAccounts/{your_uid}` with the deletion timestamp
   - Delete your sign-in record (your Apple user identifier, and your email and name if you shared them) from Firebase Authentication, and ask Apple to revoke MYO's Sign in with Apple access
   - Delete our record of your subscription (product, expiry, Apple's transaction identifier, and the free-period date stored with your account). **Deleting your account does not cancel an App Store subscription**: cancel it in your Apple Account settings, or Apple will keep charging you.
   - If you used Train with friends: remove every friend connection (for both people), any open invite, and what your friends could see

2. **Email.** Send a deletion request from the email address associated with your account to support@thecombinationrule.com. We will process it within 30 days.

Deletion is permanent. We cannot recover the data once it's gone.

**What stays after deletion.** Two small records, both described in section 5: the deletion tombstone, and the free-period record (a one-way hash of your Apple sign-in identifier with the date your free period began). Server error logs that mention your old account ID age out within 90 days. Apple keeps its own record of any purchase you made.

---

## 7. Your rights

Depending on where you live, you may have additional rights:

- **Right to access.** Request a copy of the data we hold about you. Email us.
- **Right to correct.** Most fields are editable in-app (profile, workouts). For coach memory, you can see every saved fact and keep or remove it under You → What Coach remembers. A removed fact stops being used immediately.
- **Right to delete.** Via in-app **Delete Account** or by emailing us.
- **Right to portability.** Email us; we can export your data as JSON.
- **California (CCPA/CPRA).** Same rights as above, plus the right to know what categories of data we collect, the right to opt out of any sale (we don't sell), and the right not to be discriminated against for exercising your rights.
- **Washington and Nevada.** Our [Consumer Health Data Privacy Policy](https://iron-boi.vercel.app/consumer-health-data.html) sets out your rights over health data under those states' laws.
- **EEA/UK (GDPR).** Same rights, plus right to lodge a complaint with your local supervisory authority. Lawful basis for our processing is "performance of a contract" (you asked us to coach you) and "legitimate interests" (security and abuse prevention, balanced against your privacy). For the health information you give us (health-screen answers, injuries, heart rate, recovery summaries) we rely on your explicit consent, which you give on the "Before you start" screen and can withdraw by turning the feature off or deleting your account.

---

## 8. Children

MYO is intended for users aged **18 and older**. The app asks your age during setup and only accepts 18 or over. We do not knowingly collect data from anyone under 13 (under 16 in the EEA). If we learn that we have collected data from a child below that age, we will delete it. Contact us if you believe this has happened.

---

## 9. Security

- All data is encrypted in transit (TLS) and at rest (Firebase default encryption).
- Apple App Attest + Firebase App Check verify that only legitimate MYO app builds running on real Apple devices can talk to our backend.
- Per-user write-rule allowlists prevent one user's malicious client from writing into another user's data.
- Typed and dictated messages, and the coach's written replies, pass through safety checks. In live voice the reply is spoken by the live voice service directly, so we check your own words for signs of an emergency instead.
- We do not encrypt your data with a key only you hold. If a court orders us to disclose your data, we are technically able to do so.

Despite these measures, no system is perfect.

---

## 10. Breach notification (FTC HBNR)

MYO is a "vendor of personal health records" under the FTC's Health Breach Notification Rule. If we discover a breach of security affecting unsecured user-identifiable health information (e.g., your workouts, daily checks, voice transcripts containing health detail, Apple Health recovery summaries while a reply is being written), we will:

1. Notify affected users without unreasonable delay, and no later than **60 days** after we discover it, by email and an in-app notice.
2. If 500 or more people are affected, notify the FTC at the same time and post a notice on our website; if 500 or more of them live in one state, also notify news media there. Smaller breaches are reported to the FTC in a yearly log.
3. Include in the notice: what happened, what information was involved, what we are doing about it, what you can do to protect yourself, and how to contact us.

---

## 11. Third parties we share data with

We share data only with the service providers that operate our backend:

- **Google LLC** (Firebase / Google Cloud) — hosts our database, authentication, and serverless functions, converts the coach's spoken replies to audio (Cloud Text-to-Speech, or its Gemini speech model with live voice on), and, if the app is set to Gemini, runs live voice (Gemini Live API): your voice audio goes there directly from your phone while a live conversation is open, along with the coaching context described in section 2. Depending on how we have the service set, Google may also receive coach requests directly (Gemini API) rather than through OpenRouter. Under Google's paid API terms it is not used to train their models. Google's privacy policy: https://policies.google.com/privacy
- **OpenRouter, Inc.** — routes each coach request to the language model that writes the reply. It receives the content of that request (your message plus the context described in section 3, which includes your profile and health-screen notes). OpenRouter's policy: https://openrouter.ai/privacy
- **OpenAI, L.L.C.** — with live voice on and set to OpenAI: receives your voice audio directly from your phone while a live conversation is open and returns the coach's spoken reply and a transcript, and receives the coaching context described in section 2 (profile, health-screen notes, plan, recent workouts, memory, recent conversation) so the live coach knows you; with live voice on, it may also turn the text of the app's spoken lines into audio. Under OpenAI's API terms it is not used to train their models. OpenAI's policy: https://openai.com/policies/privacy-policy
- **Apple Inc.** — when you Sign In with Apple, Apple gives us a user identifier and (if you share) your name and a relay email. If you subscribe, Apple processes the payment and tells us the status of your subscription; we do not receive your payment details. When your iPhone cannot recognize speech on-device, Apple processes your voice audio for speech recognition; that audio goes from your phone to Apple, never through us. Apple's policy: https://www.apple.com/legal/privacy/

We have no other third-party data processors. Google LLC also serves the Gemini model that OpenRouter forwards requests to. We do not share data with advertisers, data brokers, or affiliated entities.

---

## 12. Changes to this policy

When we materially change this policy, we will:

1. Update the **Effective date** at the top.
2. Post a notice in the app the next time you open it.
3. For changes that expand what we collect or how we share it, get your explicit consent before applying the new terms to existing accounts.

Minor wording changes (clarifications, typos, structural cleanup) we will silently update.

---

## 13. Contact

**The Combination Rule LLC**
support@thecombinationrule.com

For privacy-specific requests (access, deletion, portability), put "Privacy request" in the subject line and we will respond within 30 days.
