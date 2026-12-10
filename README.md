# macUnlock

Unlock an Apple Silicon Mac securely from an iPhone or iPad using Face ID (later Touch ID), with optional proximity features.

Personal project for now; a paid version may be evaluated later.

## Documents

| File | What it holds |
|---|---|
| [docs/REQUIREMENTS.md](docs/REQUIREMENTS.md) | What the app must do, by milestone |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Components, protocol, security model |
| [docs/DECISIONS.md](docs/DECISIONS.md) | Decision log: what was decided and why |
| [docs/ROADMAP.md](docs/ROADMAP.md) | Milestones, task breakdown, technical spikes |
| [docs/SETUP.md](docs/SETUP.md) | Creating the Xcode project and running on devices |
| [docs/TESTING.md](docs/TESTING.md) | Device test scenarios, results and issue list |
| [docs/CHANGELOG.md](docs/CHANGELOG.md) | What changed, by date and commit |
| [docs/GARMIN.md](docs/GARMIN.md) | Garmin watch unlock: design, protocol, build and install |
| [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) | What it takes to publish the apps officially |
| [CLAUDE.md](CLAUDE.md) | Conventions for coding sessions with Claude |

## Status

Milestones 1 and 2 run on devices: unlock from the phone, notifications, lock, auto-lock and unlocking after long idle pass (see docs/TESTING.md). Milestones 3 and 4 are skipped for now. Next: the remaining M2 tests (T21–T25) and the new UI checks (T28–T36). Garmin watch unlock works on a fēnix 8 (pair and unlock pass; T42, T44–T50 to run, docs/GARMIN.md). Changes by date are in docs/CHANGELOG.md.
