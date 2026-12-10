# CLAUDE.md — conventions for coding sessions

Read `docs/REQUIREMENTS.md`, `docs/ARCHITECTURE.md`, `docs/DECISIONS.md` and `docs/ROADMAP.md` before changing code.

## Project
- iOS app (`iOS/`), macOS menu-bar agent (`macOS/`), shared Swift package (`Packages/UnlockKit/`).
- Swift 6, strict concurrency, SwiftUI, Swift Testing for unit tests.
- Targets: current iOS/iPadOS and macOS only, Apple Silicon Macs only.

## Rules
- Security-sensitive logic (message formats, signing, verification, replay checks, pairing) lives in `UnlockKit` and has unit tests.
- The Mac user password never leaves the Mac and is never logged.
- Never weaken a check to make something work (e.g. skip signature verification, extend expiry) without recording a decision in `docs/DECISIONS.md`.
- Failure must be safe: on any error, do nothing and leave normal password entry working.
- Use Apple frameworks only (CoreBluetooth, CryptoKit, LocalAuthentication, Security, UserNotifications, AVFoundation for QR). No third-party dependencies without a decision entry.
- Log with `os.Logger` using subsystem `com.macunlock` and a category per component.

## Workflow
- `xcodebuild -scheme MacUnlock-macOS -destination 'platform=macOS' -derivedDataPath /tmp/macunlock-dd CODE_SIGNING_ALLOWED=NO build` (always pass `-derivedDataPath`: building unsigned into Xcode's own DerivedData replaces the owner's signed app and macOS drops its Accessibility permission) (and `MacUnlock-iOS` with `generic/platform=iOS`) and `swift test` in `Packages/UnlockKit` work here. Running on devices, Bluetooth, Face ID and lock-screen behaviour are tested by the owner in Xcode. Keep changes small enough to build and test in one go, and say exactly what to run and what to expect.
- Tick items in `docs/ROADMAP.md` as they are done; record spike results and new decisions in `docs/DECISIONS.md`.
