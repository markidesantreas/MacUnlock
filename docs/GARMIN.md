# Garmin watch unlock — plan

Status: **planned, nothing built.** Decision: D30 (proposed). Target device: Garmin fēnix 8.

## Goal
Open an app on the watch you are wearing and the Mac unlocks. **The phone app plays no part:** pairing and unlocking happen only between the watch and the Mac, and the watch is accepted on its own whether or not the phone is around. Having the watch alone must not be enough: it has to be on your wrist and unlocked with Garmin's own passcode.

## What Garmin allows (Connect IQ)
| Need | Connect IQ support | Effect on the design |
|---|---|---|
| Bluetooth to the Mac | `Toybox.BluetoothLowEnergy`, **central role only** (no GATT server). Profiles are registered up front; forum reports suggest a limit of 3. | The Mac stays the peripheral, as it is today. The watch registers one MacUnlock profile. |
| Crypto | `Toybox.Cryptography` (API 3.0+): P-256 **ECDH** (`KeyPair`, `KeyAgreement`), SHA-256, **HMAC**, AES, CMAC. **No signing (ECDSA).** | The watch proves itself with HMAC over a shared secret agreed once at pairing, not with signatures. |
| Key storage | `Application.Storage`: ordinary app storage, **no secure hardware** | Weaker than the Secure Enclave. The watch passcode and the 8-hour rule limit the damage (see "Threats"). |
| Running time | A watch app only runs while it is open | Fits "open the app to unlock". **It cannot drive proximity auto-lock.** |
| Wrist state | No official API for apps. Garmin's own passcode handles it: taking the watch off locks it and closes Connect IQ apps. | The app relies on the passcode and needs no PIN of its own. |
| Install | Load the `.prg` from the Connect IQ SDK over USB | No store review is needed for personal use. |

## Why health metrics are not used for identity
Apps only see processed values (heart rate, heart-rate variability, SpO2, stress, respiration, accelerometer), never the raw PPG signal. These values are shared by many people and change with exercise, illness and altitude, so they would let others in and lock the owner out. The Mac also could not check them: a stolen watch can simply report "match". They are left out on purpose.

## Security model
**While you wear the watch, no PIN is asked by our app.** The factors are:
1. **The watch's secret**, created at pairing and checked by HMAC on the Mac.
2. **Garmin's watch passcode with wrist detection**, turned on by the owner (Settings → Security → Passcode on the fēnix 8). You type it when you put the watch on. Taking it off locks the watch and closes our app; a thief gets five tries. The app cannot check that this setting is on, so it is a setup rule.

The **Mac decides** whether to accept the watch. All must hold:
- the Mac screen is locked;
- the watch signal is at or above the near threshold (existing `Proximity`);
- the **8-hour rule** below is met;
- the watch is not locked out (5 bad proofs in a row lock out that watch until the Mac password is typed);
- the challenge is fresh and matches the action.

### The 8-hour rule
The watch can only unlock the Mac **within 8 hours of the last time you typed the Mac's password** at the login screen (or approved with the phone app, if you use it).
- **Example:** you type the password at 09:00. Watch unlocks work until 17:00. The first unlock after 17:00 needs the password; typing it starts a new 8 hours.
- **Watch unlocks do not extend the window.** Only the password (or the phone) does. Otherwise a copied watch key could keep itself valid forever.
- **After a restart the watch never works until you type the password once.** The time of the last password unlock is kept in memory only, so a restart clears it. FileVault needs the password after a restart anyway.
- **Why:** the watch key lives in ordinary storage. The window means a lost watch or a copied key is useless overnight, after a weekend away, or after a restart, until you type the password again. It is not a full fix: a copied key works again whenever you open a new window by typing the password, so a suspected copy means removing the watch in the Mac menu. This is the same idea as Apple's rule that Touch ID and Apple Watch unlock need the password again after 48 hours or a restart.
- **Setting:** "Accept the watch for: 4 h / 8 h (default) / 24 h after a password unlock". There is no "always" option.
- **How the Mac tells:** the screen unlocks with no unlock from MacUnlock in flight → it was the password (or Touch ID). The Mac records that time. An unlock done by the watch does not update it.

### Threats
| Threat | Mitigation | Remaining risk |
|---|---|---|
| Watch stolen | Garmin passcode on removal; the Mac's 8-hour rule; 5-try lockout | Someone who knows your watch passcode. |
| Watch storage copied | The 8-hour rule; never after a restart | A copied key works next to your locked Mac whenever a window is open. No PIN slows it down. Remove and re-pair the watch to revoke it. Accepted (D30). |
| Watch taken while unlocked on the wrist | It must also be near the Mac and within 8 hours | Same as an unlocked phone in someone's hand. |
| Replay or relay | Mac-issued one-time 16-byte challenge, 15 s expiry, both IDs and the action inside the HMAC, signal-strength check | A relay attack that holds the RSSI at the Mac (same as the phone today). |
| Rogue pairing | Mac password needed to start; a 6-digit code derived from both public keys is shown on both screens and confirmed on the Mac | None if the codes are compared. |

## Protocol
The watch side has no JSON encoder for bytes and small Bluetooth writes, so watch messages use a **fixed binary layout** (big-endian, `version | type | fields...`). These are new message types in `UnlockKit`, reusing `Chunker` if the writes turn out to be small.

### Pairing (once)
1. Mac menu → **Pair Garmin watch** → type the Mac password (stored as today, D23).
2. The Mac creates a pairing P-256 key and advertises a pairing flag. The watch app (pair mode) connects.
3. `GarminHello`: the watch sends its public key `Pw` and a random `watchID`. The Mac answers with `Pm` and `macID`.
4. Both compute `shared = ECDH(...)` and `secret = HMAC-SHA256(shared, "macunlock-garmin-v1" | macID | watchID)`.
5. Both show `code = first 6 digits of SHA-256(Pm | Pw)`. The owner confirms on the Mac; the watch waits for `GarminPairOK`.
6. Watch storage keeps `secret`, `macID` and `watchID`. The Mac Keychain keeps `secret` and `watchID`. Both throw away `shared` and the pairing keys.

### Unlock
1. You open the watch app (the watch is already unlocked by its passcode) and tap Unlock.
2. It connects and sends `GarminHello(watchID)`. The Mac answers with `GarminChallenge(nonce, macID, watchID, action, expiresAt)`.
3. The watch sends `GarminProof = HMAC(secret, challenge bytes)`.
4. The Mac checks the HMAC (constant time), expiry, parties, action and its own rules above, then unlocks with the existing path. A bad proof counts toward the 5-try lockout. If the 8-hour window has passed, it tells the watch "Type your password on the Mac" and does nothing else.
5. The watch also offers **Lock** (same proof, action `lock`). The 8-hour rule does not apply to locking.

## Changes needed
### UnlockKit (with tests)
- Binary codec for `GarminHello`, `GarminChallenge`, `GarminProof` and the pairing messages.
- `GarminPairing`: shared-secret derivation and the 6-digit code.
- `Verify.garminProof`: HMAC, constant-time compare, expiry, parties, action.
- `WatchWindow`: the 8-hour rule as a pure function (last password unlock, now, window → allowed), so it can be tested.
- Tests: known-answer vectors shared with the watch app; bad proof, expired, replayed, wrong action; window open, closed, never set (after restart).

### Mac agent
- `BLEPeripheral`: a second characteristic (or service) the watch profile can register; a pairing flag in the advertisement.
- `Agent`: a watch device kind; challenge and proof handling; per-watch failure counter and lockout; time of the last password or phone unlock (in memory only).
- Menu: **Pair Garmin watch** window with the 6-digit code; the watch in the paired-device list (rename, remove); "Accept the watch for" setting; a line showing until when the watch is accepted.
- `AuditLog`: watch unlocks, failures, lockouts and "window expired" are logged separately.
- Without a phone there is no proximity auto-lock; the macOS screen-lock timer and the watch Lock button cover it.

### Watch app (new: `garmin/macUnlock/`, Monkey C, Connect IQ SDK)
- Device app for fēnix 8: views for pair, unlock/lock; result as text plus a vibration.
- Bluetooth scan for the MacUnlock service, connect, write and notify.
- ECDH, HMAC and AES with `Toybox.Cryptography`; storage of `secret`.

## Spikes (before building)
- **G1** The fēnix 8 connects to the Mac agent's peripheral with a registered custom profile and gets notifications (watch the forum note about the GAP Appearance characteristic).
- **G2** The largest write and notification sizes; does it need `Chunker`?
- **G3** ECDH and HMAC outputs match CryptoKit on the same test vectors.
- **G4** With the passcode on, taking the watch off closes the app and the watch asks for the passcode before the app can be opened again.
- **G5** Can watch app storage be read over USB while the watch is passcode-locked?
