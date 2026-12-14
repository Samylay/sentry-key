# Demo on one Mac, with the iOS simulator

The team cannot run the app on the iPhone together with a Mac for the agent, and the teacher knows it. This is the way to show SentryKey anyway: the app runs in the iOS simulator and plays the iPhone, and a real `git push` on the same Mac needs its approval.

The simulator has no Bluetooth and no camera, so two things change, and only these:

- **Transport:** the agent reaches the app over the Mac's loopback interface (TCP, `127.0.0.1`), not Bluetooth. The brief's reference architecture uses the local network between the devices ("canal chiffré et authentifié sur le Wi-Fi local", "le réseau local n'est pas de confiance"), so the transport is an untrusted pipe either way: the secure channel on top is what protects the messages.
- **Pairing:** the code is pasted into the app instead of scanned. Same code, same checks.

## What is real, what is not

| Part | In this demo |
|---|---|
| `ssh`, `git`, the server's `sshd` | Real, unmodified |
| The Mac agent, its socket and its checks | Real (`sentrykey-agent`, the same binary as with an iPhone) |
| Pairing: code, HMAC check, identity keys | Real code, code pasted instead of scanned |
| Secure channel: signed handshake, AES-GCM, counters, timestamps | Real |
| The app: approval screen, server check (`session-bind`), refusals | Real code |
| Transport | **Loopback TCP instead of Bluetooth**, simulator builds only |
| SSH key | **Emulated by the simulator**, stored on the Mac, not in a Secure Enclave chip |
| Face ID | **Simulated, and checked by the app**, not enforced by the Secure Enclave (prompt P-027) |
| iOS waking the app in the background | **Not shown**: the app must be open on screen |

Say this at the oral rather than let it be discovered. On an iPhone, the build does not contain the loopback listener, and the key is created with `.biometryCurrentSet`, so the Secure Enclave itself refuses to sign without Face ID (`SentryKey-iOS/SentryKey/Security/KeyStore.swift`).

## Once

1. Open **`SentryKey.xcworkspace`** at the repository root, and only that: it holds the app, the agent and the shared package. Opening the app's project and the agent's package in two windows makes Xcode refuse the shared package in one of them ("already opened from another project or workspace").
2. Choose the `SentryKey` scheme and an **iPhone** simulator, then Run.
3. In the simulator's menu: **Features › Face ID › Enrolled**. Without it every approval fails with "No identities are enrolled".
4. In a terminal: `cd SentryKey-macOS && swift build`.

## Pair

1. Terminal A, in `SentryKey-macOS/`:
   ```bash
   swift run sentrykey-agent pair --simulator
   ```
   It prints one line, the pairing code, valid 2 minutes. Copy it.
2. In the app: **Get started**, then **Paste** on the pairing screen. The simulator receives the Mac's pasteboard (Edit › Automatically Sync Pasteboard). If it does not:
   ```bash
   printf '%s' '<the code>' | xcrun simctl pbcopy booted
   ```
3. The app shows "Waiting for your Mac", then **Paired**. Tap Done. The terminal prints `Paired.` and the phone's public key line: keep it.

`--simulator` keeps its own folder (`~/Library/Application Support/SentryKey Simulator`), so it never replaces a paired iPhone. To pair again: `pair --simulator --replace` on the Mac, and on the app, delete it from the simulator (simulator only: never on a real iPhone, where it destroys the Secure Enclave keys).

## Push

1. Terminal A:
   ```bash
   swift run sentrykey-agent run --simulator
   ```
   It prints the socket path.
2. Terminal B, in `SentryKey-macOS/`:
   ```bash
   Scripts/demo-git-push.sh
   ```
   It finds the agent's socket, asks the agent for the phone's public key (`ssh-add -L`, which does not involve the phone) and installs it on a throwaway `sshd` on `127.0.0.1` with a bare repository, as you would on GitHub. It prints the server's host key fingerprint and the phone key it accepts. Press Enter to push a commit. `--socket` and `--key` choose another agent or key.
3. In the app: the approval sheet shows the server's fingerprint (compare it with the one the script printed) and the account. Tap **Approve**, then in the simulator's menu **Features › Face ID › Matching Face**, or:
   ```bash
   xcrun simctl spawn booted notifyutil -p com.apple.BiometricKit_Sim.pearl.match
   ```
4. Terminal B prints `PUSHED`. The agent in terminal A logs `signed`.

Then show what fails:

| Action | Expected |
|---|---|
| Deny in the app | `REFUSED`, the agent logs `refusedByPhone` |
| Non-matching face (`...pearl.nomatch`) | `REFUSED` |
| Wait 45 seconds without answering | `REFUSED`, the agent logs `timedOut` |
| Quit the app, then push | `REFUSED` at once, the agent logs `phoneUnreachable` |

The script and the agent stop with Ctrl-C. The script's server and repository live in a temporary folder deleted on exit; your `~/.ssh` and git configuration are not touched.

### Pushing to GitHub instead

Not tried yet. Add the public key line to a GitHub account (Settings › SSH and GPG keys; a test account, or remove the key afterwards), then in a test repository:

```bash
SSH_AUTH_SOCK="<socket path>" GIT_SSH_COMMAND='ssh -o IdentityFile=none -o HostKeyAlgorithms=ssh-ed25519' git push
```

The socket goes through `SSH_AUTH_SOCK` because its default path contains spaces, which `GIT_SSH_COMMAND` would split.

`HostKeyAlgorithms=ssh-ed25519` matters: the app only signs for a server that proves itself with an Ed25519 host key, and `ssh` might otherwise pick GitHub's ECDSA or RSA host key. Check the fingerprint the app shows against the one GitHub publishes in its documentation.

## The loopback transport, seen by the red team

| Question | Answer, and how to check |
|---|---|
| Is the listener in the iPhone build? | It should not be: `SimulatorListener.swift` is inside `#if targetEnvironment(simulator)`. Check: build for a device and run `strings -a` on the app binary (or `SentryKey.debug.dylib` in Debug): no `SimulatorListener`, no `NWListener`. Checked on 2026-12-13 for a Debug device build. |
| Can another machine connect? | The listener requires the loopback interface (`requiredInterfaceType = .loopback`). Check with `lsof -nP -iTCP:47591 -sTCP:LISTEN` while the app runs. |
| Can another program on the Mac connect? | Yes, like any device in Bluetooth range. It gets nothing without the paired Mac's identity key: the handshake refuses it. At most 4 connections at once. |
| Can a program take the port and pose as the phone? | It can take the port, but it cannot complete the handshake without the phone's identity key, so the agent refuses it and nothing is signed. It can deny service, which a local program can do anyway. |
| Can a program pair in the app's place? | Not without the code: the Mac only accepts a pairing request carrying the HMAC keyed by the code's secret. A test covers it (`doesNotPairWithAProgramThatDidNotSeeTheCode`). |
