# Release checklist

Everything to check before Complice goes on the App Store, and where it stands. Checked on 22 December 2026, at version 0.0.92. `AppStore.md` has the exact texts and answers to paste into App Store Connect.

**[x]** done and checked in the repository. **[ ]** still to do, by Thomas in App Store Connect or on the Mac unless it says otherwise.

## 1. Age

- [x] One minimum age everywhere: **13**. Terms, privacy policy, setup screen ("you confirm you're 13 or older") and `Legal.minimumAge`.
- [x] Age assurance where the law asks for it: `AgeCheck.swift` calls Apple's Declared Age Range API when `isEligibleForAgeFeatures` is true (iOS 26.2 or later) and keeps anyone under 13 out. The range stays on the phone. This covers:
  - Utah (accounts from 6 May 2026) and Louisiana (from 1 July 2026);
  - Brazil, Australia and Singapore (Apple's checks since 24 February 2026; they only block 18+ apps outright);
  - California's Digital Age Assurance Act (AB 1043), from **1 January 2027**: apps must ask for the age signal at download and launch, and installs from 2026 must be asked before 1 July 2027;
  - Texas (SB 2420), suspended by a court on 23 December 2025; nothing more to do unless it comes back.
- [x] GIF and sticker search capped at PG-13 (was R), so third-party content fits a 13+ app.
- [x] Under-16 social media bans don't apply: Australia's exempts messaging apps, and France's was struck down by the Constitutional Council in August 2026. Complice has no feed or discovery, so it isn't "social media" in Apple's questionnaire either.
- [ ] Enable the **Declared Age Range** capability on the App ID if Xcode doesn't do it by itself during `tools/testflight.sh` (automatic signing normally does).
- [ ] Answer the age rating questionnaire as in `AppStore.md` › Age rating, then **override to 13+**.
- [ ] If the age rating or what Complice does with data ever changes in a big way, that's a "significant change" under the US state laws: minors' parents must approve it through PermissionKit. Nothing planned needs it.

## 2. Legal pages and mentions

- [x] Privacy policy (`PRIVACY.md`): controller, what's kept and why (legal basis), how long, other services, transfers outside the EU, GDPR rights, CNIL complaint, children, deletion.
- [x] Terms of use (`TERMS.md`): minimum age, acceptable use, zero tolerance for abuse and child sexual content, licence and no warranty, French law with EU consumer protection kept.
- [x] Support page (`SUPPORT.md`): help, how to block (Leave Couple) and how to report abuse.
- [x] In the app, Settings › About (iPhone and Mac): Privacy Policy, Terms of Use, Help & Support, Report a Problem, Licenses.
- [x] Licenses screen: Complice's AGPL notice (copyright, no warranty, where the source is, as the AGPL asks), libsignal (AGPL), Phosphor Icons (MIT), GIPHY.
- [x] "Powered by GIPHY" under GIPHY results, as GIPHY's API terms ask.
- [ ] **A contact email.** The pages only point to GitHub issues, which are public. GDPR requests, abuse reports and App Review all need a private address. Once you pick one, it goes in `PRIVACY.md`, `SUPPORT.md` and App Store Connect (no new build needed).
- [ ] **French "mentions légales" (LCEN art. 6).** As a non-professional individual you can stay anonymous, but the pages must name the hosting provider of the server (name, address, phone). Tell me who hosts the VPS and I'll add it to `TERMS.md`.
- [ ] Known risk, no action: the App Store's usage rules are widely seen as adding restrictions the AGPL forbids. You can waive that for your own code, but not for libsignal, which is Signal's. Other apps ship libsignal this way and Signal hasn't objected, but only Signal could.

## 3. Privacy and data

- [x] Privacy manifests (`PrivacyInfo.xcprivacy`) in the app, widget, share and notification extensions, and the Mac app: no tracking, name and user ID for app functionality, and the reasons for using UserDefaults. Required for every upload since May 2024.
- [x] Purpose strings for the camera, saving to Photos, Face ID, local network and Bluetooth.
- [x] No tracking, ads or analytics, so no App Tracking Transparency prompt.
- [x] Deleting your data in the app (guideline 5.1.1(v)): Settings › Leave Couple.
- [ ] Enter the App Privacy answers from `AppStore.md` › App Privacy.

## 4. App Review guidelines

- [x] 1.2 (user content): Leave Couple blocks, Report a Problem reports, the terms forbid abuse, GIF search is filtered. Explained in the review notes.
- [x] 2.1 (complete, reviewable): a demo partner and step-by-step review notes.
- [x] 4.8 (Sign in with Apple): not needed, there is no login.
- [x] 5.1.1(i) (privacy policy in the app and in App Store Connect).
- [ ] Run `tools/demo-partner.sh` against the production server for the whole review, and paste the code into the review notes.
- [ ] Give App Review a contact name, phone and email.

## 5. Export and encryption

- [x] `ITSAppUsesNonExemptEncryption` is true in both apps.
- [ ] Finish the French ANSSI declaration and upload it in App Store Connect; once approved, add `ITSEncryptionExportComplianceCode` to both apps in `project.yml`. Until then, each build asks the export questions.

## 6. App Store Connect

- [ ] Agreements, tax and banking: the Free Apps agreement is enough while Complice is free.
- [ ] **Digital Services Act trader status**: declare "not a trader", or the app can't be on the EU store.
- [ ] Price (free) and countries.
- [ ] Name, subtitle, description, keywords, promotional text, categories, copyright, support, privacy and marketing URLs: all in `AppStore.md`.
- [ ] Content rights: "uses third-party content" (GIPHY).
- [ ] 6.9" screenshots and the app preview (`tools/store-shots.sh`, `store-frames.sh`, `store-preview.sh`).
- [ ] The Mac app is a separate macOS version of the same record, with its own screenshots, if it ships at the same time.

## 7. The build

- [x] Version and changelog match (`ChangelogTests`).
- [x] Icons, launch screen, portrait only, full-screen.
- [x] Notifications switch to production in the App Store export.
- [ ] Built with Xcode 26 and the iOS 26 SDK (required since 28 April 2026), from main, with `tools/testflight.sh`.
- [ ] Try the TestFlight build on both phones: setup, chat, photos, Play Mood, Leave Couple, the new links in Settings › About.
- [ ] Decide the first public version number: still 0.0.x until you say otherwise.
