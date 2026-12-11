# Device testing

Run the scenarios in order; each depends on the ones before it. Record Pass / Fail and any error text in the Result column.
Where to look when something fails: the status and error text on the phone, the status in the Mac menu, and the Mac audit entries in Console (subsystem `com.macunlock`, category `audit`; the audit.jsonl file is off, see `AuditLog.writesFile`).

## Before you start
- Mac agent built and run from Xcode (signed with your team), menu shows **Advertising**, no "Grant Accessibility" button.
- iPhone/iPad app built and run from Xcode; the Mac's row shows a green dot and **Connected**.
- Lock the Mac with ⌃⌘Q and wait 10 s before each lock-screen test, so the lock is real (not the password grace period).

## Scenarios

| # | Scenario | Steps | Expected | Result |
|---|---|---|---|---|
| T1 | Accessibility sticks | Grant Accessibility, quit and re-run the agent from Xcode twice | Grant button stays hidden after each run | Pass|
| T2 | Pairing | Remove the Mac on the phone and the phone on the Mac, pair again via QR | Same 6-digit code on both; Mac asks for password; both list each other | Pass|
| T3 | Wrong password at pairing | Pair, enter a wrong Mac password | "That password is wrong."; no device added | Invalid|
| T4 | Cancel pairing | Pair, tap "No, cancel" on the Mac | Phone shows "The Mac cancelled pairing." | Pass|
| T5 | Lock from phone | Tap **Lock** | Mac locks within 2 s; audit "Locked by iPhone" | Pass|
| T6 | Unlock from phone | Mac locked 10 s, tap **Unlock** | Face ID prompts by itself (no second tap); Mac unlocks within 2 s | Pass|
| T7 | Unlock on wake, app open | Lock Mac, wait 10 s, press a key | Mac row says "Unlock requested"; tap **Unlock** → Face ID → Mac unlocks | Pass|
| T8 | Unlock on wake, app in background (S2) | Phone unlocked, app in background; lock Mac, wake it | Notification; Approve opens app, Face ID → Mac unlocks | Pass|
| T9 | Unlock on wake, phone locked (S2) | Phone locked; lock Mac, wake it | Notification on lock screen; Approve → Face ID → Mac unlocks | Pass|
| T10 | Deny | Repeat T8, tap **Deny** on the notification (the in-app Deny button was removed 2026-12-10) | Mac stays locked; password login still works | Pass|
| T11 | Face ID fails / cancelled | Repeat T7, cancel Face ID | Mac stays locked; no lockout after one try | Pass|
| T12 | Challenge expiry | Repeat T7, wait 40 s, then approve | Rejected (expired); Mac stays locked | Pass|
| T13 | Manual login fallback | Lock Mac, type password yourself | Unlocks normally; pending request cleared | Pass|
| T14 | Display sleep (S1) | Lock, `pmset displaysleepnow`, wake, approve | Mac unlocks | Pass|
| T15 | System sleep (S1, S3, S4) | Apple menu → Sleep, wait 1 min, wake, approve | Phone reconnects within 5 s; Mac unlocks | Pass|
| T16 | Agent restart (S3) | Quit and re-run the agent from Xcode, lock the Mac, wake it and approve | Password read from Keychain while locked; unlocks | Pass|
| T17 | Phone app restart | Force-quit phone app, reopen | Status **Connected** within 5 s; T6 works | Pass|
| T18 | Out of range and back (S4) | Walk away until disconnected, return | Reconnects within 5 s without reopening the app | Pass|
| T19 | Bluetooth off/on | Toggle Bluetooth on phone, then on Mac | Reconnects both times | Pass|
| T20 | Auto-lock 30 s | Enable auto-lock, delay 30 s; phone locked, app closed; walk away or turn phone Bluetooth off | Mac locks ~30 s after the link drops (up to ~20 s more to notice) | Pass (2026-12-10, after D27)|
| T21 | Auto-lock delays | Repeat T20 with 1 min (and spot-check 5 / 10 min) | Lock follows the chosen delay | Pass|
| T22 | Auto-lock off | Disable auto-lock, walk away | Mac never locks on its own | Pass|
| T23 | Come back after auto-lock | After T20, walk back | Wake + unlock request on phone (no silent unlock unless auto-unlock is on) | Pass|
| T24 | Auto-unlock (optional) | Enable auto-unlock, Face ID within window, walk away/back | Unlocks on approach only within the Face ID window; not after phone-initiated lock | Pass|
| T25 | Calibration | Run Calibrate, follow steps | Thresholds update and T20 still works | |
| T26 | Lockout | (Needs a test build) 5 rejected messages | Challenges disabled until manual login; re-enabled after it | |
| T27 | Launch at login | Enable, log out and in | Agent running, Advertising | |
| T28 | Lock state on phone (D26) | Open app with Mac unlocked, then lock the Mac, then unlock it | Row shows "Connected · Unlocked" + **Lock**; switches to "Locked" + **Unlock** within a few s, and back | Pass|
| T29 | Face ID reuse (D25) | Settings → Ask for Face ID again: After 1 min; Unlock twice within a minute | First asks Face ID, second unlocks without a prompt; "Every time" asks both times | Pass|
| T30 | Error clears | Cancel Face ID (error shows under "Error Log"), then unlock successfully | Error Log disappears on the next attempt | Pass|
| T31 | Pairing name | Pair an iPad with the new app | Mac form shows **Device name** (prefilled "iPad") above **Mac login password**; Pair disabled until both filled | Pass|
| T32 | Rename device | Mac menu → click the device name, type a new one | Name saved; survives agent restart | Pass|
| T33 | Long idle (D28) | Keep-awake on; leave the Mac idle 30+ min, tap **Unlock** | Mac unlocks without touching it | Pass (2026-12-10)|
| T34 | Full sleep wake-up | Keep-awake off, Apple menu → Sleep, wake with a key, tap **Unlock** | Phone reconnects and unlocks (regular-app switch around sleep) | Pass (2026-12-10)|
| T35 | Settings page | Gear icon on the phone | Face ID time, Verify Face ID, Macs (swipe to remove, Pair a Mac), Connection | Pass|
| T36 | Menu text | Open Mac menu with auto-unlock on; run Calibrate | All text wraps, nothing truncated | Pass|


## Garmin watch (fēnix 8, docs/GARMIN.md)
Before: Mac agent rebuilt from Xcode; watch app built with your developer key and copied to the watch; watch passcode on (Settings → Security). Turn on "Keep this Mac reachable while idle".

| # | Scenario | Steps | Expected | Result |
|---|---|---|---|---|
| T40 | G1: watch reaches the Mac | Mac menu → **Pair Garmin watch…**; on the watch MENU → **Pair with Mac** | Watch shows Scanning → Found Mac (dBm) → Connected → Pairing → a 6-digit code. If it stops, note the last step | Pass (2026-12-10, 2nd run after I27 fix; 1st run: "Send failed") |
| T41 | Pair | Codes match on both screens → Yes, it matches → name, Mac password → Pair | Watch "Paired" and vibrates; menu lists the watch (watch icon) and "Watch accepted until …" | Pass (2026-12-10) |
| T42 | Cancel or wrong code | Pair again, click **No, cancel** | Watch "Pairing cancelled"; the earlier pairing still works | |
| T43 | Unlock on open | Lock Mac, wait 10 s, open MacUnlock on the watch | Mac unlocks within ~3 s; watch "Unlocked"; audit "Unlocked by … (dBm)" | Pass (2026-12-10) |
| T44 | Lock | Watch MENU → Lock Mac | Mac locks; watch "Locked" | |
| T45 | Window not extended | Note "Watch accepted until" time; lock, unlock with the watch; then lock and type the password | Time unchanged after the watch unlock; moves after the password | |
| T46 | G4: off the wrist | Take the watch off, try to open the app | Watch asks for its passcode first; a running app closes | Fail (2026-12-10): no passcode had been set up (I28). Covered by the wear check now (T51); passcode optional |
| T47 | G5: storage over USB | Watch passcode-locked, connect USB | Note whether the watch's files can be browsed | |
| T48 | Too far | Walk to where the Mac should lock, open the app | "Too far (… dBm)"; Mac stays locked. If T43 already said "Too far" at the desk, note the dBm and lower "Watch counts as near at" | |
| T49 | Phone and watch together | Phone app connected to the Mac, then T43 | Watch still finds the Mac and unlocks | |
| T51 | Wear check: taken off | Type the Mac password, then take the watch off for 5+ min, put it back on, lock the Mac, open the app | "Watch came off"; after typing the Mac password once, the watch unlocks again. Note how long it took after removal for this to start | Pass (2026-12-11); delay after removal not measured |
| T52 | Wear check: no false alarms | Wear the watch normally for a few hours (incl. a workout), then T43 | Unlocks without asking for the password | |
| T53 | Not on wrist | Take the watch off and open the app on the desk | "Not on your wrist" straight away; nothing is sent to the Mac | Pass (2026-12-11) |
| T55 | Kept link: lock | Unlock, then press Lock within a minute | Goes straight to "Locking", no "Scanning"; quicker than the first action | Pass (2026-12-11) |
| T56 | Kept link: unlock | Lock, then press Unlock within a minute | "Scanning" briefly, then "Unlocking" with no "Reconnecting" (if it shows "Reconnecting", scanning while connected doesn't work on the fēnix 8: tell me) | Pass (2026-12-11) |
| T57 | Link ends | After an action, wait over a minute; separately, close the app with BACK right after an action | Mac log shows the watch unsubscribing after about a minute, and at once on BACK | Pass (2026-12-11) |
| T58 | Kept link, watch off | Unlock, take the watch off, press Unlock within a minute | "Not on your wrist" | Pass (2026-12-11) |
| T59 | Auto-close | Menu → Auto-close → 30 s; leave the app alone after a result. Then set Off and wait 2 minutes | Exits about 30 s after the last change and the link drops; with Off it stays open | Pass (2026-12-11) |
| T54 | New screen | Open the app | Status on top, Unlock button below; blue arc by START, grey arc by UP; tapping the button or pressing START does the same; after unlocking the button says Lock | Pass (2026-12-11) |
| T50 | Forget | Watch MENU → Forget pairing, open app | "Not paired"; Mac unaffected (remove the watch there too) | |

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
| I10 | Background: iOS suspends the app's RSSI timer, so presence reports may stop when the phone is locked | Known limit: a locked phone in range counts as near; auto-lock fires on link loss (T20) |
| I11 | Locked phone reconnecting wasn't authenticated until it signed something, so auto-lock never armed and never fired | Fixed (D27, remembered Bluetooth identity); T20 Pass |
| I12 | Pairing token has no expiry | Known shortcut (D18) |
| I14 | T7: phone forgot the pairing after relaunch: `macs.json` write failed because Application Support didn't exist, error hidden by `try?` | Fixed; re-pair, force-quit the app, reopen, the Mac should still be listed |
| I15 | T8: tapping the notification froze then crashed the app ("Call must be made on main thread"): async `didReceive` delegate is completed off the main thread by iOS | Fixed: completion-handler delegate methods, work hops to main; approval also asks Face ID explicitly. Verify with T8 |
| I16 | T13: notification stayed after typing the password: Mac never told the phone | Fixed: Mac sends a signed `dismiss` challenge on manual unlock (D24); verify with T13 (phone log: "request dismissed by Mac") |
| I17 | T16: after an agent restart the phone kept a dead link (the system link stays up, our service vanishes) until the app was reopened | Fixed: phone rediscovers on "services changed" and retries every 3 s while the Mac app is away; verify with T16 (phone shows "Mac app not running", then "Connected") |
| I18 | T18: after going out of range the phone forgot the Mac and scanned, but connecting to the advertisement never completes here (I3), and an unfiltered scan finds nothing in the background | Fixed: phone remembers the Mac's peripheral ID and keeps a standing connect that iOS completes when back in range; state restoration on. Verify with T18, T19, and "closed by iOS" (below) |
| I19 | Notifications when the app isn't running: impossible after a swipe-away (iOS rule); after iOS closes the app, restoration should relaunch it | Restoration on (I18); verify: open app, leave it in background for hours or after heavy app use, lock Mac and wake it, notification should arrive |
| I20 | T19: Mac agent crashed when Mac Bluetooth came back on ("Characteristics cannot be added more than once"): same characteristic object re-added | Fixed: fresh service each power-on, old one removed; subscribers cleared and reported gone on power-off. Verify with T19 |
| I13 | Uncommitted work: debug and fix changes since the last commit | Fixed (committed) |
| I21 | Unlock didn't work after long inactivity, even after restarting the phone app: the Mac had gone into system sleep (Bluetooth and agent stopped) | Fixed (D28 keep-awake + regular-app switch around sleep, borrowed from BLEUnlock); T33, T34 Pass |
| I22 | Mac asked for the password ~5 times at every launch (login keychain access per item) | Expected after a rebuild; choose Always Allow. See D23 |
| I23 | Phone error message never cleared after a later success | Fixed: each action clears it; shown under "Error Log". Verify with T30 |
| I24 | Unlock button icon not showing | Fixed (fill icons, title-and-icon style). Check in T28 |
| I25 | Mac menu and Calibrate text truncated | Fixed (text wraps, windows grow). Verify with T36 |
| I26 | Paired device always named "iPhone" | Fixed: device sends its name at pairing; rename in the menu. Verify with T31, T32 |
| I27 | Watch write refused by macOS ("inactive session", ATT 242) after subscribing (T40) | Fixed: watch characteristics moved into the main service (agent quit and Mac Bluetooth toggled before the retest, so a stale Bluetooth database is not ruled out). T40 passes; iPad still works |
| I28 | Watch didn't ask for its passcode after coming off the wrist (T46); D30 relies on it | No passcode was set up. Fixed differently: wear check (D32), verify with T51–T53 |
