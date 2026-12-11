# Changelog

## Not yet committed
- Garmin watch: Auto-close setting in the menu (Off, 30 s, 1, 2 or 5 min; default 1 min).

## 2026-12-11 (Garmin)
- Garmin wear check (D32): the watch refuses when it reads no heart rate and signs when it last went onto a wrist; the Mac wants the password again after an off-wrist gap. New watch screen: status on top, Unlock/Lock button below, arcs by START and UP.
- Garmin watch: heart-rate history read while scanning; UP press opens the menu; the Bluetooth link is kept for 1 minute after each action so the next one is quicker (closed when the app closes). Yellow laptop-and-lock launcher icon.

## 2026-12-10 (Garmin)
- Garmin watch unlock (D30, D31, docs/GARMIN.md): UnlockKit watch protocol and tests; Mac watch service, Pair Garmin watch window, watch list and "Accept the watch for" setting; Connect IQ app for the fēnix 8 (pair, unlock on open, lock). Crypto checked against CryptoKit in the Connect IQ simulator. Pairing and unlock pass on the fēnix 8 after moving the watch characteristics into the main service (I27).

## 2026-12-10 (docs)
- **f355b98** Garmin watch plan (D30) and Connect IQ starter project.

## 2026-12-10
- **b2ce1dd** Simpler phone UI, lock state on phone, auto-lock and sleep fixes
  - Phone main screen: one Lock or Unlock button per Mac, picked by the Mac's lock state, with connection and state next to the name. Unlock also approves Mac-started requests; Face ID runs without a second tap.
  - Phone Settings page: Face ID reuse (every time, 15 s, 30 s, 1, 5, 10 min — D25), Verify Face ID for auto-unlock, paired Macs (remove, pair), connection and signal.
  - Errors clear on the next action and appear under "Error Log".
  - Mac sends signed lock-state updates to phones (`MacState`, D26).
  - Auto-lock works with a locked phone: the Mac remembers Bluetooth identities that signed before (D27).
  - Mac stays reachable after long idle: keep-awake toggle, on by default (D28), and a regular-app switch around system sleep (idea from BLEUnlock).
  - Pairing: the device sends its name; Mac form labeled, name first; devices renamable in the menu. Menu and windows wrap long text.
- **a69e51f** Performance: Bluetooth scan filtered to our service, scanning stops when connected, rediscovery backs off, Mac stops advertising while a phone is connected, timer tolerance, audit file off by default.
- **5f6aa84** Removed the "Recent activity" list from the Mac menu.
- **01b785a** Device-testing fixes (I14–I20), signed `dismiss` message (D24), login keychain on the Mac (D23), app icons, on-screen debug logs removed.

## 2026-12-09
- **69741cd** Milestone 2: proximity, auto-lock (30 s / 1 / 5 / 10 min), opt-in auto-unlock, calibration.
- **6fdaaa9** UnlockKit protocol, Mac agent and iOS app.
- **e5a477f** Project created.
