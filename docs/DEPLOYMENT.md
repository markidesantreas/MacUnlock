# Deployment — making the app official

Written 2026-12-10 from general knowledge of Apple's rules. Check the current App Review Guidelines, fees and trademark rules on developer.apple.com before starting.

## 1. Accounts and legal
- **Apple Developer Program ($99/year).** A free account can't publish to the App Store or notarize a Mac app, and its builds expire after 7 days.
- **Name.** Apple's trademark rules don't allow "Mac" as part of an app name ("for Mac" at the end is allowed). "MacUnlock" will likely be rejected: use e.g. "Unlock for Mac" or a new name, and check it's free on the App Store.
- **Privacy policy page.** Required even if nothing is collected ("no data leaves your devices").
- **Support page or email, terms of use** with a liability disclaimer (the app handles the Mac login password).
- **Paid apps:** tax and banking forms in App Store Connect.

## 2. Mac app — outside the App Store
- **Why not the Mac App Store:** it requires sandboxing. Typing the password at the lock screen needs Accessibility and no sandbox. Near Lock and BLEUnlock ship outside the store for the same reason.
- **Developer ID signing + hardened runtime + notarization.** Gatekeeper then opens it without warnings. Ship a signed DMG from a website.
- **Data-protection keychain.** The paid account provides the entitlement (revisit D23); this also stops the repeated "allow access" prompts.
- **Updates.** No App Store updates: Sparkle is the standard (third-party, needs a DECISIONS entry), or a simple "new version available" check.
- **First-run setup.** Guided onboarding for Accessibility, Bluetooth and launch at login instead of menu buttons.

## 3. iPhone/iPad app — App Store
- **App Review.** Explain that it pairs with your own Mac app; give a demo video and a link to the Mac app (reviewers can't test without a Mac).
- **Usage descriptions.** Clear texts for Bluetooth, camera (QR), Face ID and notifications; justify background Bluetooth in the review notes.
- **Privacy.** Privacy manifest (`PrivacyInfo.xcprivacy`, required for UserDefaults); App Store privacy labels "Data not collected".
- **Encryption export.** The app signs with CryptoKit; answer the export-compliance question in App Store Connect (signing/authentication normally qualifies for the exemption).
- **Store listing.** iPhone and iPad screenshots, description, keywords.
- **Optional.** Request the user-assigned device name entitlement, to show "Andreas's iPad" instead of "iPad".

## 4. Product work still open (see TESTING.md, DECISIONS.md)
- Run the open device tests: T25 (calibration), T26 (lockout, needs a test build), T27 (launch at login, needs a log-out and back in).
- Open issues: pairing QR has no expiry (D18); approving an old card fails (I8); Continuity-link workaround needs a DECISIONS entry (I3).
- Clean-up: Mac doesn't tell the phone to forget it when removed; green dot isn't tracked per Mac; swipe-away warning notification undecided.
- Robustness: password typing with simulated keys can break with a macOS update. Test each macOS beta, or later move to the authorization plugin (Milestone 3).
- Independent security review before others trust it with their login password.
- Beta: TestFlight (iPhone) and a notarized test build (Mac) with a few users.

## 5. Ongoing
- Yearly fee, support requests, testing against each new iOS and macOS, keeping the privacy policy current.

## Rough effort
Paperwork and signing: a few days. Review prep, onboarding and the open issues: one to three weeks. Security review: as long as the reviewer needs.
