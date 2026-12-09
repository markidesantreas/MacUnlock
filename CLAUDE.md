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
- Code is built and run by the owner in Xcode on the Mac; Claude cannot build here. Keep changes small enough to build and test in one go, and say exactly what to run and what to expect.
- Tick items in `docs/ROADMAP.md` as they are done; record spike results and new decisions in `docs/DECISIONS.md`.
