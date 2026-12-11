# Garmin watch unlock — plan

Status: **working on the fēnix 8** (2026-12-10): pairing and unlock pass (T40, T41, T43); other device tests pending. Decisions: D30, D31. Target device: Garmin fēnix 8 47/51mm (`fenix847mm`).

## Goal
Open an app on the watch you are wearing and the Mac unlocks. **The phone app plays no part:** pairing and unlocking happen only between the watch and the Mac, and the watch is accepted on its own whether or not the phone is around. Having the watch alone must not be enough: it has to be on your wrist now, and must have stayed on it since you last typed the Mac password (D32).

## What Garmin allows (Connect IQ)
| Need | Connect IQ support | Effect on the design |
|---|---|---|
| Bluetooth to the Mac | `Toybox.BluetoothLowEnergy`, **central role only** (no GATT server). Profiles are registered up front; forum reports suggest a limit of 3. | The Mac stays the peripheral, as it is today. The watch registers one MacUnlock profile. |
| Crypto | `Toybox.Cryptography` (API 3.0+): P-256 **ECDH** (`KeyPair`, `KeyAgreement`), SHA-256, **HMAC**, AES, CMAC. **No signing (ECDSA).** | The watch proves itself with HMAC over a shared secret agreed once at pairing, not with signatures. |
| Key storage | `Application.Storage`: ordinary app storage, **no secure hardware** | Weaker than the Secure Enclave. The wear check and the 8-hour rule limit the damage (see "Threats"). |
| Running time | A watch app only runs while it is open | Fits "open the app to unlock". **It cannot drive proximity auto-lock.** |
| Wrist state | No official API. Current heart rate (`Activity.getActivityInfo().currentHeartRate`) and heart-rate history (`SensorHistory`, one sample a minute, ~6 h on the fēnix 8) | The app refuses when no heart rate is read, and reports when the watch last went onto a wrist (D32). |
| Install | Load the `.prg` from the Connect IQ SDK over USB | No store review is needed for personal use. |

## Why health metrics are not used for identity
Apps only see processed values (heart rate, heart-rate variability, SpO2, stress, respiration, accelerometer), never the raw PPG signal. These values are shared by many people and change with exercise, illness and altitude, so they would let others in and lock the owner out. The Mac also could not check them: a stolen watch can simply report "match". They are left out on purpose.

## Security model
**While you wear the watch, no PIN is asked by our app.** The factors are:
1. **The watch's secret**, created at pairing and checked by HMAC on the Mac.
2. **Wear check (D32).** The watch app refuses to connect for an unlock when it reads no heart rate. With each proof it sends, signed, `wornSince`: when its heart-rate history last shows a gap (3+ minutes without a reading, or no samples for 5+ minutes). The Mac refuses ("Watch came off") unless the Mac password was typed after that time. So once the watch comes off, it is useless until you type the password again, even if someone else puts it on.
3. **Optional: Garmin's watch passcode** (Settings → Security). Recommended, because it also covers short removals the history can't see; T46 showed nothing enforces it unless you set it up.

The **Mac decides** whether to accept the watch. All must hold:
- the Mac screen is locked;
- the signal the watch measured from the Mac's advertisement, sent inside the HMAC, is at or above the near threshold (the Mac can't measure a watch's signal itself, D31);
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
- **How the Mac tells:** the watch and auto-unlock mark their unlock just before typing the password; any other unlock within 15 s of a mark is theirs, everything else counts as a password (or phone) unlock and starts a new window. It also clears the watch lockout.
- **Agent start:** if the agent starts while the screen is unlocked (the login after a restart, or a relaunch at the desk), that counts as a password unlock (D31). Pairing the watch counts too, because it asks for the password.

### Threats
| Threat | Mitigation | Remaining risk |
|---|---|---|
| Watch stolen | Wear check: the heart-rate gap means the Mac wants the password; 8-hour rule; optional Garmin passcode | A swap onto another wrist in under ~3 minutes, or one the history hasn't recorded yet (T51). |
| Watch storage copied | The 8-hour rule; never after a restart | A copied key works next to your locked Mac whenever a window is open. No PIN slows it down. Remove and re-pair the watch to revoke it. Accepted (D30). |
| Watch taken while unlocked on the wrist | It must also be near the Mac and within 8 hours | Same as an unlocked phone in someone's hand. |
| Lockout by a stranger | The watchID travels in the clear, so anyone nearby can send 5 bad proofs | The watch is locked out until you type the Mac password. Nuisance only (D31). |
| Restart with automatic login | Keep FileVault on | With automatic login the agent starts unlocked, which counts as a password unlock (D31). |
| Replay or relay | Mac-issued one-time 16-byte challenge, 15 s expiry, both IDs and the action inside the HMAC, signal-strength check | A relay attack that holds the RSSI at the Mac (same as the phone today). |
| Rogue pairing | Mac password needed to start; a 6-digit code derived from both public keys is shown on both screens and confirmed on the Mac | None if the codes are compared. |

## Protocol (as built)
- **Bluetooth:** the Mac advertises its main service (`6E1A0001-…`). The watch uses its own characteristics in that service: `6E1A0012-…` (Mac → watch, notify) and `6E1A0013-…` (watch → Mac, write). Phones never see watch traffic and the reverse. Once a watch is paired (or watch pairing is open) the Mac keeps advertising while a phone is connected, so the watch can always find it.
- **Framing:** every message is split with UnlockKit's `Chunker` (4-byte header). The watch writes 20-byte frames (16 bytes of message), one at a time, the next one after `onCharacteristicWrite`.
- **Garmin byte order:** Connect IQ private keys, public keys (X ‖ Y) and ECDH secrets are **little-endian**; CryptoKit's are big-endian. Public keys travel in Garmin's format; the Mac reverses each 32-byte half. The watch reverses its ECDH secret. Checked in the Connect IQ simulator (G3).

| Kind | Direction | Bytes after `01 kind` | Size |
|---|---|---|---|
| `01` hello | watch → Mac | watchID(16), action(1: 1 unlock, 2 lock) | 19 |
| `02` challenge | Mac → watch | macID(16), watchID(16), action(1), nonce(16), expiresAt(u32 BE, +15 s) | 55 |
| `03` proof | watch → Mac | watchID(16), rssi(i8), wornSince(u32 BE), HMAC(secret, challenge ‖ rssi ‖ wornSince)(32) | 55 |
| `04` result | Mac → watch | code(1): unlocked, locked, password needed, rejected, locked out, too far, not locked, failed, unknown watch, watch came off | 3 |
| `10` pair hello | watch → Mac | watchID(16), watch public key(64, Garmin format) | 82 |
| `11` pair reply | Mac → watch | macID(16), Mac public key(64, Garmin format) | 82 |
| `12` pair done | Mac → watch | HMAC(secret, "macunlock-garmin-paired")(32) | 34 |

- `secret = HMAC-SHA256(key: ECDH x-coordinate (big-endian), "macunlock-garmin-v1" ‖ macID ‖ watchID)`
- `code = SHA-256("macunlock-garmin-code-v1" ‖ Mac key ‖ watch key)` (raw big-endian keys), first 4 bytes as an unsigned number mod 1,000,000, 6 digits. The watch uses `Long`: Monkey C `Number` is signed 32-bit and the test vector's prefix is above 2³¹.

### Pairing (once)
1. Mac menu → **Pair Garmin watch…** (keeps advertising while the window is open).
2. Watch → menu → **Pair with Mac**. It creates a fresh P-256 key and a random `watchID` and sends pair hello.
3. The Mac checks the key is on the curve, derives the secret and the code, sends pair reply. Both screens show the code.
4. You confirm on the Mac, name the watch and type the Mac password (checked against your account; this also counts as a password unlock).
5. The Mac stores the secret in the Keychain (`com.macunlock.watch`) and the watch in `watches.json`, then sends pair done. The watch checks the tag and only then saves `secret`, `macID` and `watchID` (base64 in app storage). Cancel or a mismatch saves nothing.

### Unlock and lock
1. Opening the app starts an unlock straight away, unless no heart rate is read ("Not on your wrist", nothing is sent).
   The screen: status on the top half, one button on the bottom half (Unlock, or Lock once the Mac said it is unlocked). START does the same as the button; press UP for the menu (Unlock, Lock, Pair, Forget). Arcs at the edge mark START (blue) and UP (grey).
2. Scan for the Mac → connect → subscribe → hello. The Mac answers a paired, not locked-out watch with a challenge.
3. The watch checks the challenge names its Mac, itself and the action, and answers with the proof (including the signal strength it measured).
4. The Mac takes the challenge out of its pending list (single use), checks the HMAC in constant time and the expiry. A bad proof counts toward the 5-in-a-row lockout.
5. Lock: locks at once. Unlock: needs the screen locked, signal ≥ the watch near threshold (menu, default -75 dBm), the 8-hour window open and the watch worn since the password (`wornSince`); then it types the stored password like the phone path does. The watch shows the result and vibrates.
6. Every step is shown on the watch (Scanning → Found Mac · dBm → Connected → Unlocking → result). That screen is the G1 check.
7. After a result the watch stays connected for 1 minute, so the next action skips scan, connect and subscribe. Lock sends its hello at once. Unlock still scans first, only to get a fresh signal reading for the near check (a live link gives none); if that finds nothing in 4 s the watch shows "Reconnecting" and does a full run. Closing the app, any error, or a minute without an action ends the link.
8. Auto-close (menu → Auto-close; each press steps Off → 30 s → 1 min → 2 min → 5 min, default 1 min, saved on the watch): the app exits after that long with no button press and no status change. It never exits mid-run (pairing included).

## Where the code is
- **UnlockKit** `Watch.swift`: frames, pairing maths (`Watch.MacPairing`), `Verify.watchProof`, `WatchPolicy.windowOpen`. Tests in `WatchTests.swift`, including known answers recorded from the simulator.
- **Mac** `BLEPeripheral.swift` (watch service, keep advertising), `Agent.swift` (extension "Garmin watch": pairing, hello, proof, rules, lockout), `Stores.swift` (`PairedWatch`, `WatchStore`), `Settings.swift` (`watchWindow`), `MacUnlockAgentApp.swift` (Pair Garmin watch window, watches in the device list, "Accept the watch for").
- **Watch** `garmin/macUnlock/source`: `Session.mc` (Bluetooth and the protocol), `Protocol.mc` (bytes, crypto, framing), `Wear.mc` (heart-rate wear check), `MainView.mc`, `MainDelegate.mc`, `WatchCryptoTests.mc`.

## Build and run the watch app
- Developer key: VS Code → "Monkey C: Generate a Developer Key", kept outside the repo. Always sign with the same key, or the app can't read its stored pairing.
- Build: VS Code → "Monkey C: Build for Device" (fēnix 8 47mm), or
  `monkeyc -f garmin/macUnlock/monkey.jungle -d fenix847mm -y <key.der> -o macUnlock.prg -l 2`
- Install: connect the watch by USB and copy `macUnlock.prg` to `GARMIN/APPS/`. The fēnix 8 shows up as an MTP device, so on macOS use an MTP file tool such as OpenMTP.
- Watch tests: build with `-t`, open the simulator (`connectiq`), then `monkeydo macUnlock.prg fenix847mm -t`.

## Spikes
- **G1** The fēnix 8 connects to the Mac agent and gets notifications. **Done (T40):** works once the watch characteristics are in the main service (I27).
- **G2** Write and notification sizes. **Done:** 20-byte frames work.
- **G3** ECDH and HMAC match CryptoKit. **Done in the simulator (2026-12-10):** Garmin keys and secrets are little-endian; pairing secret, code, paired tag and proof all match the Swift known answers. Still worth one pairing on the real watch.
- **G4** With the passcode on, taking the watch off closes the app and the watch asks for the passcode. *T46: no passcode was set up, so nothing happened; the wear check (D32) now covers removal.*
- **G6** How fast does an off-wrist gap show up in the heart-rate history, and do normal dropouts while worn trigger it? (T51, T52)
- **G5** Can watch app storage be read over USB while the watch is passcode-locked?
