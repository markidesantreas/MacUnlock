# Architecture

## Components

```
macUnlock/
├── MacUnlock.xcodeproj
├── iOS/            iPhone/iPad app (SwiftUI)
├── macOS/          Mac menu-bar agent (SwiftUI, MenuBarExtra)
├── garmin/         Garmin Connect IQ watch app (garmin/macUnlock), Monkey C — see docs/GARMIN.md
└── Packages/
    └── UnlockKit/  Shared Swift package: message types, crypto, pairing logic, tests
```

| Component | Responsibilities |
|---|---|
| **iOS app** | Pairing (QR scan), Bluetooth central, receives requests, shows notifications, runs Face ID, signs approvals with its Secure Enclave key, settings per Mac |
| **Mac agent** | Menu-bar app, launched at login. Bluetooth peripheral, detects lock/wake, issues challenges, verifies signatures, stores the user's password in the Keychain, performs unlock/lock, audit log |
| **Garmin watch app** | Bluetooth central, ECDH pairing with a 6-digit code, HMAC proofs for unlock/lock, heart-rate wear check; no PIN of its own (docs/GARMIN.md, D30, D32) |
| **UnlockKit** | Platform-independent code: message encoding, signing/verification helpers, pairing state machine, replay protection. Unit-tested on the Mac without devices |

## Transport: Bluetooth LE

- **Mac = peripheral** (`CBPeripheralManager`), advertising one custom service UUID.
- **iPhone = central** (`CBCentralManager`), scanning for that service UUID. iOS allows a central to keep scanning and stay connected in the background when it scans for a specific service UUID and has the `bluetooth-central` background mode.
- Characteristics:
  - `request` (Mac → phone, notify): challenges (`unlock`, `dismiss`) and signed lock-state updates (`MacState`, D26).
  - `response` (phone → Mac, write): signed approvals, lock commands, presence reports.
- Messages are small, versioned, binary-encoded (Codable + a compact encoder) and chunked if they exceed the negotiated MTU.
- The BLE link itself is not trusted. Security comes from signatures, not from Bluetooth pairing.

## Keys and pairing

| Key | Where | Protection | Used for |
|---|---|---|---|
| Phone approval key (P-256) | iPhone Secure Enclave | `.privateKeyUsage` + `.biometryCurrentSet` (Face ID needed; by default for every use, optionally reused for up to 10 min, D25; invalidated if enrolled faces change) | Signing unlock / admin approvals |
| Phone presence key (P-256) | iPhone Secure Enclave | `.privateKeyUsage`, accessible only while the phone is unlocked (`WhenUnlockedThisDeviceOnly`) | Signing lock commands, presence reports and auto-unlock (only when the user enabled it) |
| Mac identity key (P-256) | Mac Secure Enclave | `.privateKeyUsage` | Signing challenges so the phone knows a request really comes from its paired Mac |
| Mac user password | Mac login Keychain (see D23) | Readable only by the Mac agent | Unlocking the screen |

### Pairing flow (once, in person)
1. Mac menu-bar app → "Pair new device". Mac creates a one-time pairing token and shows a QR code containing: Mac ID, Mac public key, pairing token, service UUID.
2. Phone scans the QR, creates its two Secure Enclave keys, connects over BLE.
3. Phone sends its public keys + Mac ID + pairing token, signed with both new keys.
4. Both devices compute a 6-digit confirmation code from both public keys and the token, and show it. The user confirms on both devices that they match (protects against someone in Bluetooth range impersonating either side).
5. Mac asks for the macOS user password once, verifies it, and stores it in its Keychain.
6. Each side stores the other's public key. Pairing token is discarded.

## Unlock flow (M1)

```
Mac (locked/woken)                         iPhone
──────────────────                         ──────
detect lock/wake
create challenge:
  {macID, deviceID, action=unlock,
   nonce(32B), issuedAt, expiresAt(+30s)}
sign with Mac key ───── BLE notify ──────► verify Mac signature
                                           post notification "Unlock <Mac name>?"
                                           user taps Approve → Face ID
                                           sign hash(challenge) with approval key
verify phone signature ◄──── BLE write ───
check nonce unused + not expired
mark nonce used
read password from Keychain
wake display, enter password → unlocked
log event
```

Rejected responses (bad signature, expired, reused nonce, unknown device) are logged and ignored. After 5 failures in 5 minutes, the Mac stops issuing challenges until the next manual login.

## Lock flow
Phone signs `{macID, action=lock, nonce, issuedAt}` with the presence key (no Face ID needed: locking is harmless). Mac verifies and locks.

## Proximity (M2)
- The phone reads RSSI of the connection (`readRSSI`) every few seconds while connected and reports a smoothed value to the Mac in signed presence reports.
- Mac state machine: `away` → `near` → `present`, with hysteresis and minimum durations to avoid flapping.
- `away` for N seconds, or disconnected for M seconds → auto-lock.
- A connection counts as the phone once it has signed a message; the Mac remembers that Bluetooth identity, so a locked phone that reconnects still counts as present (D19, D27).
- The agent keeps the Mac out of idle system sleep by default so Bluetooth stays up (D28); around a real sleep it becomes a regular app so Bluetooth comes back after wake.
- Approaching while locked → wake display and send an unlock challenge.
- Auto-unlock (opt-in): Mac accepts a presence-key signature instead of the approval key only if the guardrails in REQUIREMENTS FR2.3 hold. The phone attests "Face ID succeeded at time T" inside the signed message; the phone app enforces the window, the Mac enforces proximity.

## How the Mac actually unlocks
- **M1–M2 approach:** the agent detects the lock screen, wakes the display, and types the stored password with synthetic keyboard events (`CGEvent`), then Return. Requires Accessibility permission and a non-sandboxed app. This is what existing apps do. Must be proven to work on the current macOS in Spike S1.
- **M3 approach:** an authorization plugin (SecurityAgent plugin) that adds a "wait for phone approval" mechanism to authorization rights. Needed for admin prompts and likely more robust for the lock screen too. Developed and tested in a macOS VM first, because a broken plugin can block sign-in.
- `sudo` (stretch): a PAM module, separate from the authorization plugin.

## Locking the Mac
Public approach first: put the display to sleep with "require password immediately" enabled. Evaluate alternatives in Spike S1.

## Detecting lock and wake on the Mac
- `DistributedNotificationCenter`: `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked`.
- `NSWorkspace` notifications for screen sleep/wake and system wake.
- `CGSessionCopyCurrentDictionary` to confirm the current lock state before acting.

## Remote (M4) — outline only
Needs a relay because Mac and phone may not be on the same network. Options to evaluate later: CloudKit, APNs push to the phone (requires a paid developer account), or a small self-hosted relay. The same signed challenge/response messages travel through the relay unchanged, so the relay never sees anything secret. Remote unlock additionally requires the app passphrase.

## Passphrase factor
The passphrase is never stored. During setup, the phone derives a key from it (PBKDF2 / Argon2-style, high cost) and the Mac stores only a verifier. When the passphrase is required, the phone includes a proof derived from the passphrase and the challenge nonce in the signed response.

## Garmin watch (D30, D31)
Phone-free second key; protocol and file list in docs/GARMIN.md.
- `BLEPeripheral`: two watch characteristics in the main service (`watchRx` notify, `watchTx` write), routed separately from the phone's; keeps advertising while a phone is connected once a watch is paired.
- `Agent` (extension "Garmin watch"): pairing (ECDH, 6-digit code, Mac password), hello → challenge → HMAC proof, per-watch 5-in-a-row lockout. Watches live in `watches.json` with the secret in the Keychain, apart from `devices`, so they never count for proximity, auto-lock or phone challenges.
- 8-hour rule: `lastPasswordUnlock` in memory only. Set by any unlock not marked as a watch or auto-unlock, by agent start in an unlocked session, and by watch pairing. `WatchPolicy.windowOpen` decides.
- Wear check (D32): the proof carries `wornSince` (end of the last heart-rate gap); the agent refuses with "watch came off" unless `lastPasswordUnlock` is no earlier (`WatchPolicy.wornSincePassword`).
- Distance: the watch reports the signal it measured from the Mac's advertisement inside the HMAC; the Mac compares it with its own watch near threshold (default -75 dBm).
- UnlockKit `Watch.swift`: binary frames, `Watch.MacPairing`, `Verify.watchProof`, `WatchPolicy`; known-answer tests shared with the watch app's own tests.
