# Setup

## Prerequisites
- Xcode (latest), signed in with your Apple ID: Xcode → Settings → Accounts. A free Apple ID gives you a "Personal Team".
- iPhone with Developer Mode on: Settings → Privacy & Security → Developer Mode (appears after you first connect the phone to Xcode).

## 1. Create the project
1. Xcode → File → New → Project → **Multiplatform → App**. Product name `MacUnlock`, interface SwiftUI, language Swift, no storage.
2. Save it **inside this folder** (`Projects/macUnlock`), so `MacUnlock.xcodeproj` sits next to `docs/`. Untick "Create Git repository" (we'll do it ourselves).
3. A multiplatform app shares one target by default. Split it into two targets, because the Mac and phone apps do very different things:
   - Select the project → Targets → rename the existing target `MacUnlock-iOS` and set its supported destinations to iPhone and iPad only.
   - File → New → Target → macOS → App → `MacUnlock-macOS`.
   - Move the iOS sources into an `iOS/` group/folder and the Mac sources into `macOS/`.
4. Bundle identifiers: `com.<yourname>.macunlock.ios` and `com.<yourname>.macunlock.mac`. Team: your Personal Team for both.

## 2. Shared package
1. File → New → Package → Library, name `UnlockKit`, save in `Packages/`, add to the MacUnlock project.
2. For each target → General → Frameworks, Libraries → add `UnlockKit`.

## 3. iOS target settings
**Signing & Capabilities**
- Background Modes → **Uses Bluetooth LE accessories** (`bluetooth-central`).

**Info (Info.plist keys)**
| Key | Value |
|---|---|
| `NSBluetoothAlwaysUsageDescription` | "MacUnlock uses Bluetooth to talk to your paired Mac." |
| `NSFaceIDUsageDescription` | "Face ID confirms it's you before unlocking your Mac." |
| `NSCameraUsageDescription` | "The camera scans the pairing code shown on your Mac." |

## 4. macOS target settings
**Signing & Capabilities**
- **Remove App Sandbox** (needed to post keyboard events and, later, install the authorization plugin).
- Keep **Hardened Runtime**.

**Info**
| Key | Value |
|---|---|
| `LSUIElement` | YES (menu-bar app, no Dock icon) |
| `NSBluetoothAlwaysUsageDescription` | "MacUnlock uses Bluetooth to talk to your iPhone." |

**Permissions to grant on first run** (System Settings → Privacy & Security)
- Bluetooth
- Accessibility (to enter your password on the lock screen)

## 5. Run
- Select `MacUnlock-iOS` + your iPhone → Run. First time: on the iPhone, Settings → General → VPN & Device Management → trust your developer certificate.
- Select `MacUnlock-macOS` + My Mac → Run.
- Free provisioning expires after **7 days**: just run from Xcode again.

## 6. Version control
In Terminal, in this folder:
```sh
git init
git add .
git commit -m "Project setup and planning docs"
```
`.gitignore` is already provided.

## Safety net while developing
- Keep your Mac password handy. The app never replaces normal password entry, so you can always type it.
- Before Milestone 3 (authorization plugin), set up a macOS VM and make sure you can SSH into your real Mac or boot into Recovery.
