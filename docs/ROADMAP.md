# Roadmap

Each milestone ends with something usable on real devices. Do the spikes first: they test the riskiest assumptions before the real code depends on them.

## Milestone 0 — Project setup
- [x] Create the Xcode project with iOS and macOS targets (see SETUP.md)
- [x] Create the local Swift package `UnlockKit` and link it to both targets
- [x] `git init`, add `.gitignore`, first commit
- [x] Run an empty app on the iPhone and on the Mac (skipped; both build)

## Technical spikes (throwaway code, before M1)
| ID | Question | Pass criteria |
|---|---|---|
| **S1** | Can a non-sandboxed Mac app with Accessibility permission wake the display and type the password into the lock screen on the current macOS? How do we lock the screen reliably? | Lock → script unlocks within 2 s, 10/10 times, including after display sleep and system sleep |
| **S2** | Can the iOS app, backgrounded and with the phone locked, receive a BLE notify from the Mac, post a notification, and sign with a Face ID–protected Secure Enclave key from the notification action? | Approve from the lock screen without opening the app; if impossible, record the fallback (action opens the app) |
| **S3** | Can the Mac agent read the stored password from the Keychain while the screen is locked? | Read succeeds while locked, after sleep, and after the agent restarts |
| **S4** | Does BLE reconnect reliably after the Mac sleeps/wakes and the phone goes in and out of range? | Reconnect within 5 s of wake, 10/10 times |

Record the results in DECISIONS.md.

## Milestone 1 — Unlock the lock screen
**UnlockKit**
- [x] Message types: `Challenge`, `Approval`, `LockCommand`, `PairingRequest`, `PairingResponse`, versioned envelope
- [x] Encoding/decoding + chunking for BLE MTU
- [x] Signing and verification helpers (CryptoKit P-256, Secure Enclave keys on device, software keys in tests)
- [x] Replay protection: nonce store, expiry checks
- [x] Confirmation-code derivation for pairing
- [x] Unit tests for all of the above

**Mac agent**
- [x] Menu-bar app, launch at login (`SMAppService`)
- [x] BLE peripheral: advertise service, `request`/`response` characteristics
- [x] Pairing UI: QR code, confirmation code, password entry + verification, Keychain storage
- [x] Lock/wake detection
- [x] Challenge issuing and response verification
- [x] Unlock (from S1) and lock — code written, S1 not yet run
- [x] Audit log (Console; file off by default) — "Recent activity" list removed 2026-12-10
- [x] Accessibility permission onboarding

**iOS app**
- [x] BLE central with background scanning/reconnect
- [x] Pairing: QR scanner, key creation, confirmation code
- [x] Notification with Approve / Deny actions — Approve opens the app (S2 decides if it can sign in the background)
- [x] Face ID signing of approvals
- [x] Main screen: one Lock or Unlock button per Mac by lock state, connection next to the name; Settings page for the rest

*Run on devices 2026-12-10: T1–T19 pass (see TESTING.md).*

**Done when:** you lock the Mac, a notification arrives on the iPhone, Face ID → Mac unlocked, and a replayed approval is rejected.

## Milestone 2 — Proximity and auto-lock
- [x] RSSI sampling and smoothing on the phone; signed presence reports
- [x] Proximity state machine on the Mac with hysteresis
- [x] Auto-lock on away / disconnect
- [x] Wake + prompt on approach
- [x] Opt-in auto-unlock with guardrails
- [x] Per-Mac settings UI (auto-lock toggle + 30 s / 1 / 5 / 10 min delay, auto-unlock + Face ID window, thresholds) — passphrase left for M4
- [x] Calibration helper ("stand at your desk", "walk away")

*Auto-lock passes on devices (T20, after D27). T21–T25 still to run.*

## Device-testing follow-ups (2026-12-10)
- [x] Simpler phone UI and Settings page; Unlock approves automatically (D25)
- [x] Face ID reuse window: every time, 15 s, 30 s, 1, 5, 10 min (D25)
- [x] Mac lock state shown on the phone (D26)
- [x] Auto-lock with a locked phone (D27)
- [x] Reachable after long idle: keep-awake + regular-app switch around sleep (D28)
- [x] Device name sent at pairing; rename in the Mac menu
- [x] App icons; debug logs removed; Bluetooth/timer performance pass

## Milestone 3 — Admin prompts (skipped for now, D29)
- [ ] Set up a macOS VM for plugin development (UTM or Virtualization framework)
- [ ] Minimal authorization plugin that logs and passes through
- [ ] Phone-approval mechanism for admin rights, with password fallback
- [ ] Safe install/uninstall script with automatic rollback
- [ ] Decide whether to move lock-screen unlock to the plugin
- [ ] (Stretch) PAM module for `sudo`

## Milestone 4 — Remote lock/unlock (skipped for now, D29)
- [ ] Choose a relay (CloudKit / APNs / self-hosted) — may require a paid developer account
- [ ] Passphrase factor end to end
- [ ] Remote unlock off by default, per-Mac toggle

## Milestone G — Garmin watch unlock (D30, D31, docs/GARMIN.md)
- [x] Spike G1: fēnix 8 connects to the Mac, writes and gets notifications (T40, after I27)
- [x] Spike G2: 20-byte frames via `Chunker` work (82-byte pairing messages went through, T40)
- [x] Spike G3: ECDH/HMAC match CryptoKit (Connect IQ simulator; keys and secrets are little-endian)
- [ ] Spike G4: passcode closes the app when the watch comes off (owner, T46)
- [ ] Spike G5: storage readable over USB while passcode-locked? (owner, T47)
- [x] UnlockKit: watch frames, pairing maths, `Verify.watchProof`, 8-hour window rule, known-answer tests
- [x] Mac: watch service and routing in `BLEPeripheral`; keeps advertising once a watch is paired
- [x] Mac: "Pair Garmin watch" window with the 6-digit code; watches in the device list (rename, remove)
- [x] Mac: challenge/proof handling, 5-in-a-row lockout, 8-hour rule and setting, audit entries
- [x] Watch app (`garmin/macUnlock/`): pair, unlock on open, lock, forget; crypto tests pass in the simulator
- [x] Device test scenarios in TESTING.md (T40–T47)
- [x] Wear check: refuse when not worn, Mac refuses after an off-wrist gap (D32)
- [x] Watch screen: status half, button half, arcs by START and UP
- [ ] Spike G6: how fast an off-wrist gap shows in the history (T51, T52)
- [ ] Owner: run T42, T44, T45, T47–T54 on the fēnix 8 (T40, T41, T43 pass)

## Later / paid version
- Touch ID testing, Apple Watch, multiple-user Macs, notarized installer, privacy policy, security review.
