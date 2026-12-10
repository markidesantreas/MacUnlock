# Device testing

Run the scenarios in order; each depends on the ones before it. Record Pass / Fail and any error text in the Result column.
Where to look when something fails: the status and error text on the phone, the status in the Mac menu, and the Mac audit entries in Console (subsystem `com.macunlock`, category `audit`; the audit.jsonl file is off, see `AuditLog.writesFile`).

## Before you start
- Mac agent built and run from Xcode (signed with your team), menu shows **Advertising**, no "Grant Accessibility" button.
- iPhone app built and run from Xcode, status **Connected**.
- Lock the Mac with ⌃⌘Q and wait 10 s before each lock-screen test, so the lock is real (not the password grace period).

## Scenarios

| # | Scenario | Steps | Expected | Result |
|---|---|---|---|---|
| T1 | Accessibility sticks | Grant Accessibility, quit and re-run the agent from Xcode twice | Grant button stays hidden after each run | Pass|
| T2 | Pairing | Remove the Mac on the phone and the phone on the Mac, pair again via QR | Same 6-digit code on both; Mac asks for password; both list each other | Pass|
| T3 | Wrong password at pairing | Pair, enter a wrong Mac password | "That password is wrong."; no device added | Invalid|
| T4 | Cancel pairing | Pair, tap "No, cancel" on the Mac | Phone shows "The Mac cancelled pairing." | Pass|
| T5 | Lock from phone | Tap **Lock** | Mac locks within 2 s; audit "Locked by iPhone" | Pass|
| T6 | Unlock from phone | Mac locked 10 s, tap **Unlock**, Face ID | Mac unlocks within 2 s | Pass|
| T7 | Unlock on wake, app open | Lock Mac, wait 10 s, press a key | "Unlock request" card on phone; approve → Mac unlocks | Pass|
| T8 | Unlock on wake, app in background (S2) | Phone unlocked, app in background; lock Mac, wake it | Notification; Approve opens app, Face ID → Mac unlocks | Pass|
| T9 | Unlock on wake, phone locked (S2) | Phone locked; lock Mac, wake it | Notification on lock screen; Approve → Face ID → Mac unlocks | Pass|
| T10 | Deny | Repeat T7, tap **Deny** | Mac stays locked; password login still works | Pass|
| T11 | Face ID fails / cancelled | Repeat T7, cancel Face ID | Mac stays locked; no lockout after one try | Pass|
| T12 | Challenge expiry | Repeat T7, wait 40 s, then approve | Rejected (expired); Mac stays locked | Pass|
| T13 | Manual login fallback | Lock Mac, type password yourself | Unlocks normally; pending request cleared | Pass|
| T14 | Display sleep (S1) | Lock, `pmset displaysleepnow`, wake, approve | Mac unlocks | Pass|
| T15 | System sleep (S1, S3, S4) | Apple menu → Sleep, wait 1 min, wake, approve | Phone reconnects within 5 s; Mac unlocks | Pass|
| T16 | Agent restart (S3) | Quit and re-run the agent from Xcode, lock the Mac, wake it and approve | Password read from Keychain while locked; unlocks | Pass|
| T17 | Phone app restart | Force-quit phone app, reopen | Status **Connected** within 5 s; T6 works | Pass|
| T18 | Out of range and back (S4) | Walk away until disconnected, return | Reconnects within 5 s without reopening the app | Pass|
| T19 | Bluetooth off/on | Toggle Bluetooth on phone, then on Mac | Reconnects both times | Pass|
| T20 | Auto-lock 30 s | Enable auto-lock, delay 30 s; walk away | Mac locks ~30 s after "away"; not before | |
| T21 | Auto-lock delays | Repeat T20 with 1 min (and spot-check 5 / 10 min) | Lock follows the chosen delay | |
| T22 | Auto-lock off | Disable auto-lock, walk away | Mac never locks on its own | |
| T23 | Come back after auto-lock | After T20, walk back | Wake + unlock request on phone (no silent unlock unless auto-unlock is on) | |
| T24 | Auto-unlock (optional) | Enable auto-unlock, Face ID within window, walk away/back | Unlocks on approach only within the Face ID window; not after phone-initiated lock | |
| T25 | Calibration | Run Calibrate, follow steps | Thresholds update and T20 still works | |
| T26 | Lockout | (Needs a test build) 5 rejected messages | Challenges disabled until manual login; re-enabled after it | |
| T27 | Launch at login | Enable, log out and in | Agent running, Advertising | |

## Issue list

| # | Issue | Status |
|---|---|---|
| I1 | Keychain -34018: data-protection keychain needs an entitlement the free team lacks | Fixed (D23, login keychain) |
| I2 | Pairing deadlock: phone waited for code confirmation before the Mac could show it | Fixed (phone sends request right after scan) |
| I3 | Phone can't connect to the Mac's advertised MacUnlock address; connect never completes | Worked around: phone uses the link iOS already holds to the Mac (Continuity). Needs a DECISIONS entry |
| I4 | Reconnect: system-link lookup only runs at app launch; a dropped link falls back to scanning, which doesn't work on this Mac | Open: re-check system links on disconnect / periodically, pending connect to the known Mac |
| I5 | Debug shortcuts in code: 2-sighting gate. Scan filtered to our service again and on-screen debug logs removed 2026-12-10 | Open: remove/restore after T15–T19 pass |
| I6 | Accessibility lost after rebuilds: Mac app was ad-hoc signed, and unsigned CLI builds overwrote Xcode's app | Fixed in code (team signing, separate CLI build folder); verify with T1 |
| I7 | `noAccessibility` counted as an attack and triggered the 5-failure lockout | Fixed (local failures recorded, not counted) |
| I8 | "digestMismatch" when approving an old card after a newer challenge replaced it | Open, minor: phone should drop a card once its challenge is superseded or expired |
| I9 | Notification vs. card: with the app open the phone shows a card, not a notification | Expected; noted for T7/T8 |
| I10 | Background: iOS suspends the app's RSSI timer, so presence reports may stop when the phone is locked | Open: watch in T20/T23 |
| I11 | Locked phone reconnecting isn't authenticated until it signs something, so auto-lock may fire | Known (D19); watch in T20 |
| I12 | Pairing token has no expiry | Known shortcut (D18) |
| I14 | T7: phone forgot the pairing after relaunch: `macs.json` write failed because Application Support didn't exist, error hidden by `try?` | Fixed; re-pair, force-quit the app, reopen, the Mac should still be listed |
| I15 | T8: tapping the notification froze then crashed the app ("Call must be made on main thread"): async `didReceive` delegate is completed off the main thread by iOS | Fixed: completion-handler delegate methods, work hops to main; approval also asks Face ID explicitly. Verify with T8 |
| I16 | T13: notification stayed after typing the password: Mac never told the phone | Fixed: Mac sends a signed `dismiss` challenge on manual unlock (D24); verify with T13 (phone log: "request dismissed by Mac") |
| I17 | T16: after an agent restart the phone kept a dead link (the system link stays up, our service vanishes) until the app was reopened | Fixed: phone rediscovers on "services changed" and retries every 3 s while the Mac app is away; verify with T16 (phone shows "Mac app not running", then "Connected") |
| I18 | T18: after going out of range the phone forgot the Mac and scanned, but connecting to the advertisement never completes here (I3), and an unfiltered scan finds nothing in the background | Fixed: phone remembers the Mac's peripheral ID and keeps a standing connect that iOS completes when back in range; state restoration on. Verify with T18, T19, and "closed by iOS" (below) |
| I19 | Notifications when the app isn't running: impossible after a swipe-away (iOS rule); after iOS closes the app, restoration should relaunch it | Restoration on (I18); verify: open app, leave it in background for hours or after heavy app use, lock Mac and wake it, notification should arrive |
| I20 | T19: Mac agent crashed when Mac Bluetooth came back on ("Characteristics cannot be added more than once"): same characteristic object re-added | Fixed: fresh service each power-on, old one removed; subscribers cleared and reported gone on power-off. Verify with T19 |
| I13 | Uncommitted work: debug and fix changes since the last commit | Open |
