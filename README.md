# SentryKey

**Your iPhone as a hardware SSH key for your Mac.**

Malicious npm/PyPI packages routinely search developer machines for `~/.ssh` and other plain-text credentials. With SentryKey, the SSH private key is generated inside the iPhone's Secure Enclave and never leaves it, so there is nothing on the Mac to steal.

Master 2 group project: *"Make the iPhone a security device"*.

## How it works

```sh
 ssh / git ──► SentryKey agent (Mac) ══ encrypted channel (Bluetooth) ══► SentryKey app (iPhone)
               SSH_AUTH_SOCK                                            verifies the server itself
               forwards sign requests                                   Face ID on every request
          ◄── signature, checked by the agent ◄═════════════════════════ Secure Enclave signs (P-256)
```

1. **Pairing, once:** the Mac shows a QR code with its identity public key and a one-time secret. The iPhone scans it, creates its keys in the Secure Enclave, and sends their public halves back, authenticated with an HMAC keyed by the secret. The Mac checks it and confirms the same way.
2. **Each connection:** a handshake of ephemeral P-256 ECDH keys signed by both identity keys, then AES-256-GCM with one key and one counter per direction. Every message carries a counter and a timestamp; a replayed, reordered or altered message closes the channel.
3. **Sign request:** `ssh` gives the agent the server's `session-bind@openssh.com` proof and the data to sign. The agent forwards both. The iPhone checks the server's signature itself and identifies the server by its host-key fingerprint: it never trusts a host name from the Mac.
4. **Approval:** if the app is not on screen, a local notification asks the user to open it; it names neither the server nor the account, since it shows on the lock screen. The app shows the server and the account, and the user approves with Face ID or denies. No automatic approval, no session approval: every signature needs its own Face ID.
5. **Signature:** the Secure Enclave signs with an `ecdsa-sha2-nistp256` key protected by `biometryCurrentSet`. The agent checks the signature against the key recorded at pairing, then returns it to `ssh`.

**Security goal:** Face ID on every signature, enforced by the Secure Enclave rather than by app code. A compromised Mac cannot get a signature without the user's face, and cannot extract the key.

**Trade-off:** each `ssh` connection or `git push` costs one Face ID.

**Why Bluetooth:** it is the only link through which iOS wakes a suspended app when the Mac reaches it (`bluetooth-peripheral` background mode), so the phone can stay in a pocket. The local network the brief proposes would need the app open on screen. The simulator has no Bluetooth, so the demo replaces it with a loopback connection carrying the same messages; the Bluetooth code exists on both sides but has never run.

## Status

| What | State |
|---|---|
| Shared protocol package: SSH formats, ssh-agent messages, secure channel, pairing, approval checks | Done. 168 tests |
| Mac agent: ssh-agent socket, request queue, secure link, pairing store | Done. 73 tests, and real OpenSSH logins in scripts |
| iPhone app: pairing, approval screen, server check, Secure Enclave key, notifications | Done, run in the iOS simulator only |
| **End to end** | **Runs in the simulator:** a real `git push` on a Mac, approved in the app in the iOS simulator, over loopback instead of Bluetooth ([`docs/SIMULATOR_DEMO.md`](docs/SIMULATOR_DEMO.md)). **Never run on an iPhone** |
| Bluetooth on both devices | Written and builds; never run |
| Does iOS wake the app in the background over Bluetooth? | The riskiest open question, still open ([`docs/BLE_WAKE_TEST.md`](docs/BLE_WAKE_TEST.md)) |
| Hash-chained audit log, recovery key, Mac menu bar app | Not written (J4) |

What separates this from a shippable product: [`docs/PRODUCTION_CHECKLIST.md`](docs/PRODUCTION_CHECKLIST.md).

## Try it

```sh
(cd SentryKeyProtocol && swift test)
(cd SentryKey-macOS && swift test && Scripts/try-with-local-ssh.sh)
```

Then the demo on one Mac, with the app in the simulator: [`docs/SIMULATOR_DEMO.md`](docs/SIMULATOR_DEMO.md). Open `SentryKey.xcworkspace` in Xcode, not the projects one by one.

CI runs on every pull request: Gitleaks, both packages' tests, and code scanning (CodeQL on all the Swift code, shellcheck, actionlint, and a check that no third-party dependency came in). See `CONTRIBUTING.md`.

## Deliverables

The brief's list ("Livrables et évaluation"), and where each one is.

| Deliverable | Where | State |
|---|---|---|
| Git repository with its review history | This repository: pull requests and their template | Partial. Pull requests #10 to #18 were merged without a recorded review (prompt P-028). Every merge needs a GitHub review by a teammate who is not the author |
| Security dossier: STRIDE and crypto choices | [`docs/THREAT_MODEL.md`](docs/THREAT_MODEL.md), [`docs/CRYPTO_CHOICES.md`](docs/CRYPTO_CHOICES.md), [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md), [`docs/red-team/README.md`](docs/red-team/README.md) | Written. The crypto choices still need the security architect's check |
| Commented prompt journal | [`docs/PROMPT_JOURNAL.md`](docs/PROMPT_JOURNAL.md) | Kept up to date. Most entries still wait for their "Human verification", which only the team can write |
| Cross audit report and fixes | J4 | Not in this repository yet |
| Live demo and individual oral | [`docs/SIMULATOR_DEMO.md`](docs/SIMULATOR_DEMO.md) | The demo runs in the simulator; its limits are listed there |

## Constraints

- **Free Apple developer account:** no push notifications, iCloud, NFC, AutoFill or Network Extension. An installed app expires after 7 days.
- **No device build for the demo:** the team cannot run the app on the iPhone together with a Mac, so the demo runs in the iOS simulator. There, the key is emulated and Face ID is checked by the app, not the Secure Enclave (prompt P-027).
- **Test device, when available:** iPhone 14 Pro.
- **Crypto:** CryptoKit, Security.framework and LocalAuthentication only. No homemade crypto, no third-party dependency.

## Milestones

| Milestone | Deliverable | Status |
|---|---|---|
| J1 · Scoping | Validated topic + [STRIDE threat model](docs/THREAT_MODEL.md) | ✅ |
| J2 · Architecture | [Architecture](docs/ARCHITECTURE.md), [justified crypto choices](docs/CRYPTO_CHOICES.md) | ✅ written, crypto choices to validate |
| J3 · MVP | `git push` signed by the iPhone | ✅ [demo](docs/SIMULATOR_DEMO.md) |
| J4 · Cross-audit | Audit of another group's app (OWASP MASVS) + fixes to ours | ⏳ |
| J5 · Defense | Live demo + individual oral | ⏳ [demo procedure](docs/SIMULATOR_DEMO.md) |

## Repository layout

| Path | Contents |
|---|---|
| `SentryKeyProtocol/` | Shared Swift package: SSH wire formats, ssh-agent messages, secure channel, pairing, approval checks. See its README |
| `SentryKey-iOS/` | iPhone app (SwiftUI) and its Xcode project. See its README |
| `SentryKey-macOS/` | Mac agent: the ssh-agent socket, the request queue, the secure link, Bluetooth and simulator links, a stand-in phone for development, and the demo scripts. See its README |
| `SentryKey.xcworkspace` | Opens the app, the agent and the shared package together in Xcode |
| `docs/ARCHITECTURE.md` | The reference design: keys, flows, platform constraints, open questions |
| `docs/CRYPTO_CHOICES.md` | Each cryptographic choice, why, what was rejected, and where it is in the code |
| `docs/THREAT_MODEL.md` | STRIDE threat model, with its status at J3 |
| `docs/FLOWS.md` | Flow diagrams of pairing, channel, signing and recovery |
| `docs/SIMULATOR_DEMO.md` | The demo on one Mac: the app in the iOS simulator, a real `git push` through the agent |
| `docs/BLE_WAKE_TEST.md` | The device test for the riskiest open question. Not run yet |
| `docs/PRODUCTION_CHECKLIST.md` | Everything that must change before SentryKey could ship |
| `docs/PROMPT_JOURNAL.md` | Mandatory log of every AI prompt used on the project |
| `docs/red-team/README.md` | Red team guide: attacker model, Bluetooth primer, attack decision trees |
| `docs/UI_RESEARCH.md` | Real-app screens studied before designing the iPhone UI |
| `CONTRIBUTING.md` | Team rules: reviews, AI usage, commits |
| `.github/pull_request_template.md` | Review checklist applied to every merge |
