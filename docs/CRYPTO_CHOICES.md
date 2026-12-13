# Cryptographic choices, and why

The brief asks for justified crypto choices (J2). This file gathers them in one place, as they stand in the code. The choices and their reasons come from `docs/ARCHITECTURE.md` and the prompt journal (entry numbers in brackets); this file introduces no new choice. In the "Rejected" column, an alternative without an entry number is the assistant's reasoning, never discussed by the team: confirm or remove it.

Rules applied everywhere: CryptoKit, Security.framework and LocalAuthentication only. No custom crypto, no third-party library, no MD5, SHA-1, ECB or fixed IV. Randomness comes from the system's cryptographic generator (`SymmetricKey(size:)`, `SystemRandomNumberGenerator`).

**Status:** written by the assistant from the code (prompt P-031). The security architect must check each row against the code before it is handed in.

## Keys

| Choice | Why | Rejected | Code |
|---|---|---|---|
| SSH key `ecdsa-sha2-nistp256`, generated in the iPhone's Secure Enclave | The Secure Enclave only holds P-256 keys, and a key that never leaves the chip is the whole point. OpenSSH and GitHub accept this key type. | Ed25519: not supported by the Secure Enclave, so the key would live in app memory. | `SentryKey-iOS/SentryKey/Security/KeyStore.swift` |
| Access control `WhenUnlockedThisDeviceOnly` + `.privateKeyUsage` + `.biometryCurrentSet` | Face ID on every signature, enforced by the chip, not by the app. `ThisDeviceOnly`: never in a backup or iCloud. `biometryCurrentSet`: a newly enrolled face cannot use the key. | A reuse window or session approval after one Face ID [P-013]. Automatic approval [P-005]. `.userPresence`, which also accepts the passcode. | same |
| Cost of `biometryCurrentSet` | Re-enrolling Face ID destroys the key for good. Accepted, with a recovery key on paper (J4, not written yet). | | `docs/ARCHITECTURE.md`, Recovery |
| Separate identity keys, one per device, used only for the channel | A key is never used in two roles: the SSH key signs logins only. The phone's identity key has no Face ID condition and is usable after first unlock, so the app can answer the handshake when iOS relaunches it in the background with the phone locked. | Reusing the SSH key for the handshake: every connection would need Face ID, and a handshake signature could be confused with an SSH signature. | `IdentityKeyStore.swift`, `SentryKey-macOS/Sources/SentryKeyAgent/PairingStore.swift` (`MacIdentityKey`) |
| Mac identity key in the Mac's Secure Enclave | Malware that reads the Mac's files cannot copy it to pose as the Mac. | A key in a file or in the login Keychain. | `PairingStore.swift` |

## Pairing

| Choice | Why | Rejected | Code |
|---|---|---|---|
| QR code with the Mac's identity public key and a 32-byte one-time secret | The QR code is the only channel that does not cross the radio: it gives the phone the Mac's real key. | Exchanging keys over Bluetooth alone: a man in the middle swaps them. | `SentryKeyProtocol/.../Pairing/PairingMessages.swift` |
| HMAC-SHA256, keyed with the secret, over a labelled transcript of the three public keys, one label per direction | Proves the phone saw the screen, and binds both answers to exactly these keys. Different labels: one side's tag can never be replayed as the other's. | Comparing fingerprints on both screens: it authenticated the Mac but not the phone's key [P-004]. A PAKE: not in CryptoKit. | `Pairing.swift` |
| The code is valid 2 minutes, for one phone; a wrong HMAC does not spend it | Short exposure. Otherwise any device in range could cancel a pairing by answering first. | | `PairingLimits.offerLifetimeSeconds` |
| Phone keys checked at pairing: valid P-256 points, identity key different from the SSH key | Enforces role separation on the Mac side too. | | `Pairing.swift` |

## Channel

| Choice | Why | Rejected | Code |
|---|---|---|---|
| Ephemeral P-256 ECDH, each ephemeral key signed by the identity key | Mutual authentication with the keys recorded at pairing, and forward secrecy: stealing an identity key later does not decrypt past sessions. | A channel without forward secrecy or key separation, as first designed [P-004]. TLS: not available over Bluetooth with CryptoKit alone, and certificate pinning adds more than it protects here. | `SentryKeyProtocol/.../Channel/SecureChannel.swift`, `HandshakeMessages.swift` |
| What each handshake signature covers | Mac: version, both fingerprints, its nonce, its ephemeral key, timestamp. Phone: version, both fingerprints, both nonces, both ephemeral keys. Different labels, so one cannot be taken for the other. | | `HandshakeMessages.swift` (`signedBytes`) |
| HKDF-SHA256; salt = both nonces; info = label, version, both fingerprints, direction | A new key pair for each session, and one key per direction, so a message sent back to its author never decrypts. | One key for both directions. | `SecureChannel.swift` |
| AES-256-GCM; nonce = 64-bit counter padded to 96 bits; counter and timestamp authenticated as associated data | Authenticated encryption. A nonce never repeats under one key: keys are per session and direction, the counter only goes up, and the channel closes before it could wrap. | Random 96-bit nonces: safe, but give no ordering, so replay would need another mechanism. | `SecureChannel.swift` (`seal`, `open`) |
| Replay: the receiver accepts only the next counter; every message carries a timestamp, refused outside ±300 seconds | A captured message cannot be replayed, reordered or dropped unnoticed. The brief asks for nonce, counter and timestamp. | | `ChannelLimits.clockToleranceSeconds` |
| Replayed handshake: the phone keeps the nonces of the Mac hellos it accepted within the clock window (1024 at most), and refuses new hellos when full | The Mac speaks first, so its signature cannot cover the phone's nonce. A recorded hello is refused before the phone signs anything. Full cache: fail closed. | A third handshake message (would remove the dependence on clocks; left as a possible improvement). | `RecentHelloNonces` in `SecureChannel.swift` |
| After any failure the channel refuses everything | A tampered or replayed message ends the session; the next request does a new handshake with new keys. | Skipping a bad message and continuing. | `SecureChannel.swift` |
| "Every message is signed" (brief) | The handshake is signed by both identity keys; every following message is authenticated by AES-GCM under keys derived from it. Signing each message would add cost and stop no further attack. | ECDSA on every message. | `docs/ARCHITECTURE.md`, Channel |
| `channelReset` is not authenticated | It only makes the Mac reconnect, which jamming the radio achieves anyway. | | `TransportMessage.swift` |

## Signing an SSH login

| Choice | Why | Rejected | Code |
|---|---|---|---|
| The phone verifies the server itself, from `session-bind@openssh.com`: the server's host key signature over the session identifier | The ssh-agent protocol carries no host name, and the Mac is untrusted. The phone never believes a host name from the Mac. | Showing the host name the Mac reports [P-004: the Mac could fake it]. | `SentryKeyProtocol/.../Approval/`, `SentryKey-iOS/SentryKey/Security/HostVerifier.swift` |
| Ed25519 host keys only, with CryptoKit's `Curve25519.Signing` | The one host key type CryptoKit verifies directly. GitHub and current OpenSSH servers have one. | RSA host keys: would need code outside CryptoKit. | `HostKeySignature.swift` |
| The data to sign must be an SSH login for that same session; forwarded sessions refused | The phone signs logins it can identify, nothing else, so it cannot be used as a general signing oracle. | Signing any data the Mac sends. | `LoginApproval.swift` |
| Servers shown by SHA-256 host key fingerprint, in `ssh-keygen -l` format, with a name the user gives on first use | A fingerprint cannot be chosen by the Mac. Logs hold fingerprints, never names. | | `Fingerprint.swift`, `KnownHosts.swift` |
| The Mac checks the phone's signature with the public key recorded at pairing before `ssh` sees it | A wrong answer never reaches `ssh`. | | `P256SignatureVerifier.swift` |
| At most 5 prompts per 60 seconds, then 120 seconds of refusals | Stops prompt flooding ("MFA fatigue"). Values not measured. | | `PromptRateLimiter.swift` |

## Not done yet

- **Audit log** with a hash chain (SHA-256): the history is in memory only (`AppModel.swift`, `TODO(J4)`).
- **Recovery key** on paper: designed in `docs/ARCHITECTURE.md`, not written.
- **The simulator demo** weakens two rows on purpose, in simulator builds only: the key is emulated and Face ID is checked by the app (prompt P-027). See `docs/SIMULATOR_DEMO.md`.
