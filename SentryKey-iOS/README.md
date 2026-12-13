# SentryKey iOS app

The iPhone side of SentryKey, in SwiftUI with Apple's own controls (Form, List, ShareLink, VisionKit's QR scanner). Screen layouts were studied on real apps first: see [docs/UI_RESEARCH.md](../docs/UI_RESEARCH.md).

**Status:** builds with Xcode 27.2 for the simulator and for a device. In the simulator it runs end to end with the Mac agent: pairing by pasted code, the secure channel over loopback, the approval screen with simulated Face ID, and a real `git push` (`docs/SIMULATOR_DEMO.md`). It has not been run on an iPhone, so the Secure Enclave key with Face ID, Bluetooth and the background notification are unexercised.

## What works today (once built)

1. Welcome, then pairing: scan the Mac's QR code (paste it in the simulator), which creates the SSH key and the identity key in the Secure Enclave, then wait for the Mac's confirmation.
2. Home: the key's fingerprint, and Share / Copy of the public key line for GitHub or `authorized_keys`.
3. Settings › **Show a demo request** (Debug builds): the phone plays the server and `ssh`, then runs the real path: login checks, server signature check (`HostVerifier`), the approval sheet, Face ID, and a Secure Enclave signature.
4. Recent requests list, and named servers (swipe to delete).
5. A local notification when a request arrives while the app is not on screen. It names neither the server nor the account, since it shows on the lock screen. To try it: Settings › **Show a demo request in 5 seconds**, then leave the app.

## Not done yet

- **Bluetooth has never been run.** `Bluetooth/BLEPeripheral.swift` carries pairing and the secure channel on an iPhone, and builds, but no device has exercised it. `PhoneLinkController.swift`, shared with the simulator link, has run in the simulator. In Debug builds, **Pair without a Mac (demo)** on the pairing screen creates the SSH key alone, so the demo request can be tried without any Mac.
- **Audit log** with a hash chain (the history is in memory only).

## Open and build

Open `SentryKey.xcworkspace` at the repository root in Xcode 16 or later: it holds this project, the Mac agent and the shared package. Opening this project and the agent's package in two windows makes Xcode refuse the shared package in one of them. The project is committed, so there is nothing to create.

- The `SentryKey` folder is a synchronized group: a file added to the folder is part of the target without touching the project.
- The local package `../SentryKeyProtocol` is already linked, the minimum deployment is iOS 17.0, and the camera, Face ID and Bluetooth usage descriptions are set in the build settings. `Info.plist` adds the `bluetooth-peripheral` background mode, which build settings cannot express.
- The project file was written by hand and validated with `xcodebuild`, not created from Xcode's template. It has no asset catalog, so the app has no icon yet.

**On the simulator** (no signing needed): pick an iPhone simulator and Run, and enable Features › Face ID › Enrolled. The QR scanner is not supported there, so pairing takes a pasted code instead, and the app listens on the Mac's loopback interface instead of Bluetooth: see `docs/SIMULATOR_DEMO.md`. The simulator cannot tie a key to Face ID, so there the app checks Face ID itself (prompt P-027).

From the command line, at the repository root:

```bash
xcodebuild -project SentryKey-iOS/SentryKey.xcodeproj -scheme SentryKey \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
```

If `xcode-select` still points at the Command Line Tools and you cannot change it, set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` instead.

**On the iPhone 14 Pro:** in the target's Signing & Capabilities, choose your Personal Team and replace the placeholder bundle identifier `com.example.SentryKey` with one of your own. Do not commit that change.

## Try it on the iPhone

1. On the pairing screen, tap **Pair without a Mac (demo)** (Debug builds).
2. Settings › Show a demo request.
3. Check the sheet: "New server", a fingerprint, account `git`. Type a name, tap Approve, look at the phone.
4. Back on Home, the request shows as Signed. Run the demo again: it shows a new fingerprint, because each demo uses a new server key.

## Bluetooth test log

In Debug builds, Settings › **Bluetooth test log** lists what the app did each time a Mac reached it (connected, handshake accepted, request received, notification posted, answer sent), with the state the app was in. It holds event names and times only. It is the phone's half of `docs/BLE_WAKE_TEST.md`.

## Security review

Needs line-by-line human review, as CLAUDE.md requires:
- `Security/KeyStore.swift`: Secure Enclave key, Keychain item, Face ID evaluation.
- `Security/HostVerifier.swift`: the server signature check.
- `AppModel.swift`: the order of checks in `receive(...)` and the timeout and Face ID race in `approve(...)`.
