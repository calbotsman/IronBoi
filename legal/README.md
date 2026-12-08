# Legal documents

This directory holds documents that must be hosted publicly for the App Store submission and ongoing compliance.

## Files

- **`privacy-policy.md`** — the source-of-truth privacy policy in Markdown. Edit this when policy changes are needed; regenerate the HTML.
- **`terms-of-use.md`** and **`consumer-health-data.md`** — drafts from the second legal read (2026-12-02): MYO's own terms (not linked from the app yet) and the short policy Washington and Nevada ask for. Their HTML copies are `public/terms-of-use.html` and `public/consumer-health-data.html`. See `docs/launch/app-store-submission.md` section 6.
- **`privacy-policy.html`** — a single-file, self-contained HTML version; `public/privacy-policy.html` is the hosted copy and must be identical. No external scripts, no fonts loaded from the network, no trackers. Drop it on any static host.

## Deployment options

Pick whichever is least friction:

### Option A — Firebase Hosting (you already have Firebase)

```bash
# First time only
firebase init hosting
# Pick "Use an existing project" → your IronBoi project
# Public directory: "legal"
# Single-page app: No
# Set up automatic builds: No

# Edit firebase.json to limit the hosting "public" target to this dir
# (so it doesn't try to host the PWA at the same time).

firebase deploy --only hosting
```

The policy will be at `https://<your-project>.web.app/privacy-policy.html`.

### Option B — Vercel / Netlify / GitHub Pages

Drop `privacy-policy.html` into any static host. The page is fully self-contained — no build step required.

### Option C — Your existing marketing site

Copy the HTML body into your CMS. Adjust the styles to match your site's theme.

## What URL to give Apple

In **App Store Connect → App Privacy** there is a "Privacy Policy URL" field. Put the publicly-reachable URL of `privacy-policy.html` there.

In the **PrivacyInfo.xcprivacy** manifest (already shipped in the iOS app), the declared data types must match what's described here. Cross-check before submission:

| In privacy-policy.md (Section 2) | In PrivacyInfo.xcprivacy |
|---|---|
| Email address | `NSPrivacyCollectedDataTypeEmailAddress` |
| Name | `NSPrivacyCollectedDataTypeName` |
| User ID (Firebase Auth UID) | `NSPrivacyCollectedDataTypeUserID` |
| Voice audio | `NSPrivacyCollectedDataTypeAudioData` |
| Coach history / memory facts / daily checks | `NSPrivacyCollectedDataTypeOtherUserContent` |
| Workouts | `NSPrivacyCollectedDataTypeFitness` |
| Health screen answers, injuries, height and weight, live heart rate, recovery summary | `NSPrivacyCollectedDataTypeHealth` |
| Pregnancy / postpartum answer in the health screen | `NSPrivacyCollectedDataTypeSensitiveInfo` |
| Age, sex or gender, goals, equipment, schedule | `NSPrivacyCollectedDataTypeOtherDataTypes` |
| Usage counters | `NSPrivacyCollectedDataTypeProductInteraction` |
| Subscription status (product, expiry, Apple transaction id) | `NSPrivacyCollectedDataTypePurchaseHistory` |
| Free-period record (hash of the Apple sign-in identifier, kept after deletion) | `NSPrivacyCollectedDataTypeUserID` |

If you add data collection later, BOTH this policy and the manifest must be updated together.

## When to update

- Adding a new third-party data processor (analytics, error reporting, etc.) → update §11.
- Adding HealthKit ingestion → update §2 to remove the "not currently collected" note and add a HealthKit row.
- Changing retention period → update §5.
- Turning on "Train with friends" → the policy says it is not switched on in this version. Have the friends text (§1, §2, §3, §6) reviewed, then take those words out.
- Material change → bump the "Effective date" + post an in-app notice (§12 promises this).
