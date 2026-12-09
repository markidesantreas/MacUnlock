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
