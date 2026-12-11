# Decision log

Newest at the bottom. Each entry: what was decided, why, and what would make us revisit it.

## D1 — Personal project first (2026-12-09)
Build for the owner's own devices with a free Apple ID. Evaluate a paid version later.
- Consequence: apps must be reinstalled from Xcode every 7 days (free provisioning). No push notifications, so remote unlock (M4) will need a paid account or a non-APNs relay.
- Revisit: when moving to a paid/public version.

## D2 — Apple Silicon, current macOS only (2026-12-09)
No Intel or older-macOS support. Allows modern Swift, SwiftUI, CryptoKit and the Mac's Secure Enclave without compatibility code.

## D3 — Face ID first, Touch ID later (2026-12-09)
The owner has no Touch ID device. LocalAuthentication handles both; Touch ID needs testing only.

## D4 — FileVault first login out of scope (2026-12-09)
FileVault requires the password before macOS loads. Typing it once after a restart is accepted.

## D5 — Build order: lock screen → auto-lock → admin prompts → remote (2026-12-09)

## D6 — Approval: Face ID default, optional passphrase per Mac, passphrase mandatory for remote (2026-12-09)
Proposed by Claude when the question was left open; adopt unless changed.

## D7 — Proximity prompts, never unlocks by default; auto-unlock is a user option, off by default (2026-12-09)
Auto-unlock comes with guardrails (phone unlocked, recent Face ID, near threshold, relock on leave). See REQUIREMENTS FR2.3.

## D8 — The Mac password never leaves the Mac (2026-12-09)
Stored in the Mac Keychain only. The phone proves identity with a Secure Enclave signature over a one-time challenge. Nothing sent over Bluetooth or the network can unlock the Mac on its own.

## D9 — Bluetooth LE: Mac is peripheral, phone is central (2026-12-09)
iOS lets a central scan for a known service and stay connected in the background; peripheral mode on iOS is heavily restricted in the background. The Mac is a stable place to advertise.
- Revisit: if background wake-ups on iOS prove unreliable (Spike S2).

## D10 — Two Secure Enclave keys on the phone (2026-12-09)
An approval key that needs Face ID on every use, and a presence key usable while the phone is unlocked (for lock commands, presence reports and opt-in auto-unlock). Keeps the biometric guarantee for unlocks while allowing background presence updates.

## D11 — Unlock by typing the stored password for M1–M2; authorization plugin for M3 (2026-12-09)
Simulated typing is simple and proven by existing apps, but needs Accessibility permission. The authorization plugin is the supported hook but can block sign-in if buggy, so it is built later and tested in a VM.
- Revisit: if Spike S1 shows typing into the lock screen no longer works on the current macOS.

## D12 — Mac app is not sandboxed and is distributed outside the App Store (2026-12-09)
Posting keyboard events and (later) installing an authorization plugin are not allowed in the sandbox. Hardened runtime stays on.

## D13 — Shared Swift package `UnlockKit` (2026-12-09)
Protocol and crypto code lives in one package used by both apps and unit-tested on the Mac.

## D14 — Planning docs live in the repo as Markdown (2026-12-09)
This folder is the single source of truth for decisions and plans.

## D15 — Extra message `UnlockRequest` for the phone's Unlock button (2026-12-09)
The Mac is the only side that issues challenges, so the phone's manual Unlock button sends a presence-key-signed `UnlockRequest`; the Mac replies with a normal challenge that still needs Face ID. It unlocks nothing by itself.

## D16 — One key pair per phone, shared across Macs; Mac identity key is a Secure Enclave key blob in the Keychain (2026-12-09)
Simpler than per-Mac keys and keeps FR1.7 working. The Mac stores the `SecureEnclave.P256` `dataRepresentation` in its data-protection keychain.
- Revisit: if Spike S3 or free-provisioning entitlements stop the Mac keychain write from working.

## D17 — Notification Approve action opens the app, then Face ID (2026-12-09)
Until Spike S2 shows signing from the lock screen works, the Approve action uses `.foreground`. FR1.4 allows this fallback.

## D18 — Pairing token has no expiry timer yet (2026-12-09)
It lives until pairing completes or is cancelled (closing the pairing window cancels). Add a timeout before anyone else uses this.

## D19 — "Present" means an authenticated Bluetooth link, not just any connection (2026-12-09)
A Bluetooth connection only counts as the phone after it sends a valid signed message (a presence report, approval, lock or unlock request). An unrelated device connecting cannot hold off auto-lock. A phone that is connected but locked cannot sign reports (presence key is `WhenUnlocked`), so it counts as near for as long as the link stays up; only a dropped link or a signed "far" reading starts the away timer.
- Limitation: if the phone is locked when it reconnects, nothing authenticates it until it sends a signed message (e.g. approving a challenge), so the Mac may auto-lock after the delay. Revisit after real-world tests (S4).

## D20 — Auto-lock settings live on the Mac; delay options 30 s, 1 min, 5 min, 10 min (2026-12-09)
The Mac enforces locking, so its menu holds the toggle and delay. One delay covers both "phone far away" and "phone disconnected". Off by default. After an auto-lock the Mac will not lock again until the phone has been near again, so a manual unlock while the phone is away is not undone.

## D21 — Auto-unlock only on wake or approach, never continuously (2026-12-09)
Off by default and only available while auto-lock is on (so the Mac re-locks when you leave). It is armed for 15 s after the display wakes or the phone approaches, and then needs: Mac locked, not locked out, a signed report under 12 s old, signal at or above the near threshold, and Face ID in the app within the chosen window (15 min / 1 h / 4 h; the Mac checks the signed timestamp). A phone-initiated lock blocks auto-unlock until the phone leaves and returns. Known trade-off: anyone who wakes the Mac while your unlocked phone is nearby gets in.

## D22 — Distances are dBm thresholds with a hysteresis band, set by calibration (2026-12-09)
Defaults: near -65 dBm, away -80 dBm. The calibration window measures "at desk" and "where it should lock" for 8 s each, then sets away = a quarter of the way from the far reading to the desk reading and near at least 6 dB above it. Needs at least 15 dB of difference.
- Risk: iOS suspends timers in the background, so signed readings may stop when the app is not running. Treated as "no reading", not "away".

## D23 — Mac uses the login keychain, not the data-protection keychain (2026-12-10)
First device run failed with `-34018` (missing entitlement): the data-protection keychain needs a restricted entitlement a free Personal Team does not provide. The Mac agent now stores the password and the Secure Enclave key blob in the login keychain. It is protected by the user's login, and the item is tied to the app's code signature, so after a rebuild macOS may ask once to allow access (choose Always Allow). The password still never leaves the Mac. The `AfterFirstUnlockThisDeviceOnly` attribute no longer applies.
- Revisit: with a paid account, move back to the data-protection keychain. Spike S3 must confirm reads work while the screen is locked.

## D24 — "Dismiss" is a Mac-signed challenge with action `dismiss` (2026-12-10)
When the Mac is unlocked another way (typed password), it sends each phone holding a live request a challenge with `action: .dismiss`, signed and verified like any challenge. The phone drops its card and notification. It is never approvable: `Verify.approval` rejects approvals for any challenge whose action isn't `unlock`, and the Mac never keeps it as pending. A replayed dismiss can only clear a card, so it needs no replay guard. Chosen over a new message type to reuse the existing signature, party and expiry checks.

## D25 — Phone can reuse a Face ID for up to 10 minutes; in-app Unlock approves without a second tap (2026-12-10)
Settings → "Ask for Face ID again": Every time (default, unchanged behaviour), 15 s, 30 s, 1 min, 5 min or 10 min (5 and 10 min added the same day). Within that time the phone signs approvals with the last Face ID-evaluated `LAContext` instead of prompting again. The approval key still needs Face ID (`.biometryCurrentSet`); only the prompt is skipped, the context lives in memory only, and the keys stay unusable while the phone is locked. Tapping Unlock in the app marks that Mac for 30 s; its challenge is then approved straight away (Face ID or reuse) instead of waiting for a tap on Approve. Requests started on the Mac still need Approve.
- Risk: with reuse on, someone holding your unlocked phone within the window can approve a Mac-started request without Face ID.

## D26 — Mac tells the phone whether its screen is locked (2026-12-10)
New Mac-signed `MacState` message (`locked: Bool`, 30 s expiry), sent to each authenticated phone when the screen locks or unlocks, on a phone's first signed message per connection, and at most every 20 s alongside presence reports. The phone verifies it like a challenge and keeps only the newest `issuedAt` per Mac, so a replay can't roll it back. It only picks which button the app shows (Unlock when locked, Lock when unlocked, both when unknown); it never authorises anything.

## D27 — The Mac remembers a phone's Bluetooth identity once it has signed (2026-12-10)
Fixes the D19 limitation: a phone that reconnected while locked (after a Mac app restart, Bluetooth toggle or walking back into range) could not sign, so the Mac never counted it as present, never armed auto-lock, and never locked. Now, once a connection sends a valid signed message, the Mac stores that connection's Bluetooth identifier (`CBCentral.identifier`) for the device, and a later subscription from the same identifier counts as that phone straight away. Removing a device forgets its identifiers.
- Why it is acceptable: the identifier comes from the phone's resolvable Bluetooth address, which only devices holding its identity key can produce, and presence still decides only lock timing and the approach wake-up. Auto-unlock still needs a fresh signed reading with a recent Face ID time; unlocking still needs a Face ID approval.
- If macOS gives the phone a new identifier, it falls back to D19 behaviour (wait for a signed message).

## D28 — The Mac agent keeps the Mac out of idle sleep by default (2026-12-10)
After long inactivity macOS put the Mac into system sleep (power log: "Entering Sleep state", system sleep after 1 min), which stops the agent and Bluetooth; the phone could not unlock until someone touched the Mac. Third-party Bluetooth peripherals can't wake a sleeping Mac, so the agent holds a `PreventUserIdleSystemSleep` power assertion. The display still sleeps and the screen still locks; closing a laptop lid still sleeps it. A menu toggle ("Keep this Mac reachable while idle", on by default) turns it off for people who prefer saving power.

## D29 — Milestones 3 and 4 are skipped for now (2026-12-10)
Admin prompts (M3: authorization plugin, PAM) and remote lock/unlock (M4: relay, passphrase) are on hold. Focus stays on finishing and polishing M1–M2 on devices. Their tasks stay in ROADMAP.md, unticked, to pick up later.

## D30 — Garmin watch as a phone-free unlock key (2026-12-10)
Plan in docs/GARMIN.md. A Connect IQ app on a fēnix 8 pairs with and unlocks the Mac on its own, without the phone. Garmin offers ECDH and HMAC but no signing and no secure key storage, so the watch proves itself with HMAC over a secret agreed at pairing (6-digit code compared on both screens). No app PIN: while you wear the watch, Garmin's own passcode with wrist detection (which must be on) is the second factor. The Mac only accepts the watch when it is near, within 8 h of the last password (or phone) unlock, never before the first password after a restart, and locks the watch out after 5 bad proofs. Watch unlocks never extend the 8 h.
- Weaker than phone approval (Secure Enclave + Face ID): the secret sits in ordinary watch storage, and a copy of it works next to the locked Mac whenever an 8 h window is open, until the watch is removed and re-paired. Accepted for convenience; the window keeps a lost watch or copied key useless outside working hours and after restarts.
- Health metrics are not used to identify the wearer: apps only see processed values that many people share.
- Adds a second toolchain (Monkey C, Connect IQ SDK) for the watch app only, in `garmin/macUnlock/`. The Mac and UnlockKit stay Apple frameworks only.

## D31 — Garmin watch: how it was built (2026-12-10)
Details of D30 that the plan left open or got wrong:
- **Distance comes from the watch.** CoreBluetooth gives a peripheral no signal strength for a connected central, so the Mac can't measure the watch. The watch sends the RSSI it measured from the Mac's advertisement, inside the HMAC, and the Mac compares it with the watch near threshold. Like the phone's signed reports, this trusts the paired device; a relay can't raise it without the secret.
- **Own characteristics in the main service.** The watch uses `6E1A0012-…` (notify) and `6E1A0013-…` (write), so it never receives phone messages and phones never see its frames. First built as a second service (`6E1A0011-…`); on the first T40 run macOS refused the watch's write ("Unable to write attribute … for inactive session", ATT result 242) before the agent saw it, so the characteristics moved into the main service. After that (and a Mac Bluetooth restart) pairing and unlocking work; which of the two fixed it is not isolated. Once a watch is paired, or watch pairing is open, the Mac keeps advertising while a phone is connected (it used to stop); a small power cost.
- **What counts as a password unlock.** Any screen unlock not marked by the watch or auto-unlock (marks expire after 15 s), the agent starting while the screen is unlocked (the login after a restart, or a relaunch at the desk), and pairing a watch (it checks the password). Watch and auto-unlocks no longer clear the phone lockout either; only those password unlocks do.
- **Garmin byte order.** Connect IQ keys and ECDH secrets are little-endian (seen in the simulator); public keys travel in Garmin's format and the Mac reverses each half. Pinned by known-answer tests on both sides.
- **No AES at pairing.** Nothing secret is sent: each side derives the secret itself; the Mac proves it got the same one with an HMAC tag, and the watch saves nothing until that tag checks out.
- **Opening the app unlocks.** The app starts an unlock as soon as it opens (the original idea); START repeats, the menu has Lock, Pair and Forget.
- **Challenge lifetime 15 s**, one pending challenge per watch, removed on first use.
- **Own near threshold for the watch**, default -75 dBm (a guess), set in the menu ("Watch counts as near at"). The watch measures from the wrist, so the phone's calibration doesn't apply.
- **Accepted gaps:** (1) with FileVault off and automatic login on, the agent starts in an unlocked session after a restart, which counts as a password unlock, so the watch works without the password being typed; keep FileVault on. (2) The watchID travels in the clear, so someone nearby can send hellos (replacing the pending challenge) or 5 bad proofs to lock the watch out until the password is typed. Nuisance only, like the phone's failure counter.

## D32 — Garmin watch: refuse after it came off the wrist (2026-12-10)
T46 showed Garmin's passcode only protects the watch if the owner sets it up, so D30's "the passcode is the second factor" was not enforced. Now:
- The watch app reads the current heart rate; with none, it shows "Not on your wrist" and doesn't connect for an unlock (locking still works).
- Each proof carries `wornSince`, inside the HMAC: the end of the last gap in the heart-rate history (3+ invalid samples in a row, or no samples for 5+ minutes). Without a gap it carries on from its last check while the history (about 6 h) still overlaps it; otherwise it takes the oldest sample, which errs towards asking for the password.
- The Mac refuses ("Watch came off") unless the last password (or phone) unlock is no earlier than `wornSince` minus 60 s (clock difference). So a watch taken off you is useless until you type the Mac password again, whoever wears it.
- Limits: a swap onto another wrist in under ~3 minutes, or one the history hasn't recorded yet, isn't seen (forum reports suggest recent history can lag; T51 measures it). Normal sensor dropouts shorter than 3 minutes are ignored, so they don't force a password. Garmin's passcode stays recommended on top.
- Health data stays on the watch; only the one timestamp is sent.
