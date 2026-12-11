# Requirements

## Scope and audience
- Personal use first: free Apple ID, apps run only on the owner's devices. A paid version may be evaluated later.
- Mac: Apple Silicon only, current macOS release only.
- Phone/tablet: iPhone and iPad, current iOS/iPadOS release.
- Biometrics: Face ID first (the owner's device). Touch ID later; same APIs, needs testing on a Touch ID device.
- FileVault is on. The first login after a restart is always done by typing the password. The app handles unlocks only after that.

## Functional requirements (in build order)

### M1: Unlock the lock screen
- **FR1.1** Pair an iPhone/iPad with a Mac once, in person: QR code shown on the Mac, plus a confirmation code shown on both devices.
- **FR1.2** When the Mac wakes or is locked, the paired phone receives an unlock request as a notification.
- **FR1.3** Approving requires Face ID (the device passcode is Apple's built-in fallback). The user may let one Face ID cover approvals for up to 10 minutes (D25).
- **FR1.4** The user can approve from the notification. Opening the app is acceptable as a fallback if iOS requires it.
- **FR1.5** The user can lock and unlock the Mac manually from the phone app. The app shows only the button that applies to the Mac's current lock state (D26).
- **FR1.6** The Mac user's password is stored only on the Mac and never leaves it.
- **FR1.7** Multiple paired phones per Mac and multiple Macs per phone. The data model supports this from day one; the UI can come later.

### M2: Proximity and auto-lock
- **FR2.1** When the phone comes near, the Mac wakes and the phone gets an approval request. Nothing unlocks without approval by default.
- **FR2.2** Auto-lock: the Mac locks when the phone moves away, or stays disconnected for a configurable time.
- **FR2.3** Auto-unlock: an option the user turns on per Mac. Off by default. Guardrails:
  - the phone must be unlocked;
  - Face ID must have succeeded in the app within a configurable window (default 60 minutes);
  - the phone must be within the "near" threshold;
  - the Mac re-locks when the phone moves away.
- **FR2.4** Configurable near/away thresholds per Mac.

### M3: Admin prompts
- **FR3.1** Approve macOS dialogs that ask for an administrator password from the phone, with Face ID.
- **FR3.2** (Stretch) Approve `sudo` in Terminal from the phone.

### M4: Remote lock/unlock
- **FR4.1** Lock and unlock the Mac when the phone is not nearby, over the network.
- **FR4.2** Remote unlock requires Face ID plus the app passphrase.
- **FR4.3** Remote unlock can be disabled per Mac and is off by default.

### G: Garmin watch unlock (D30, D31, docs/GARMIN.md)
- **FRG.1** Pair a Garmin watch (fēnix 8) with the Mac without the phone: Mac password to start, 6-digit code confirmed on the Mac.
- **FRG.2** Opening the watch app while wearing the watch (or tapping Unlock) unlocks a locked Mac with no further PIN; a Lock action locks it. The watch works on its own, with or without the phone.
- **FRG.3** The Mac accepts the watch only when it is near (signal measured by the watch) and within a set time (4/8/24 h, default 8 h) of the last password or phone unlock. Watch unlocks don't extend it; after a restart the password is needed once first.
- **FRG.4** 5 wrong proofs lock out the watch until the Mac password is typed.
- **FRG.5** Watch unlocks, failures and lockouts appear in the Mac audit log.
- **FRG.6** An unworn watch doesn't unlock; after the watch has come off the wrist, the Mac needs its password typed once before the watch works again (D32).

## Approval factors
- Face ID is the default factor.
- Garmin watch: watch secret plus the wear check (worn now, and since the last password); no app PIN. Garmin's passcode recommended (D30, D32).
- Optional app passphrase as a second factor, configurable per Mac. Mandatory for remote unlock.

## Non-functional requirements
- **NFR1** No secret that could unlock the Mac ever travels over Bluetooth or the network.
- **NFR2** Recorded or replayed messages are useless (one-time challenges with short expiry).
- **NFR3** Target under 2 seconds from tapping Approve to the desktop.
- **NFR4** Mac agent idle CPU near zero; phone battery impact similar to a fitness-band app.
- **NFR5** Every unlock, lock and failed attempt is logged on the Mac and viewable in the menu-bar app.
- **NFR6** Failing safe: if anything breaks, normal macOS password entry still works.

## Out of scope (for now)
- First login after a restart (FileVault).
- Intel Macs and older macOS versions.
- Apple Watch app.
- App Store distribution.
