# Changelog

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
