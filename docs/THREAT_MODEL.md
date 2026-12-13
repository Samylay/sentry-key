# SentryKey STRIDE Threat Model

**Status:** J1 design artifact. This model describes the intended design; it is not evidence that the mitigations have been implemented or tested. Where the design changed since J1, and what the code does today, is in the last section, ["Status at J3"](#status-at-j3).

## System and security goals

SentryKey lets an iPhone hold an SSH signing key while a macOS SSH agent relays signing requests over an encrypted Bluetooth Low Energy (BLE) channel. The private key is generated and used in the iPhone Secure Enclave and is not exported to the Mac. The iPhone applies policy before signing. The Mac receives only the public key and signatures.

The security goals are:

- Keep the SSH private key unavailable to the Mac, including if ordinary Mac files are read by malware.
- Authenticate the paired Mac and protect request/response integrity and confidentiality in transit.
- Prevent replay or alteration of signing requests and enforce the iPhone's approval policy.
- Make approval decisions auditable without treating the log as proof that a compromised endpoint behaved honestly.

## Scope, assumptions, and trust boundaries

In scope: QR-based pairing, key generation/storage/use, BLE transport, the Mac SSH agent, request validation, approval policy, signatures, and the decision log. The SSH server and the wider Apple operating systems are external dependencies.

Assumptions to validate during implementation: CryptoKit provides the approved primitives; the Secure Enclave key is P-256 and access-controlled with `biometryCurrentSet`; pairing uses ECDH P-256, HKDF, and AES-GCM; requests carry a nonce, monotonic counter, timestamp, host context, and key identifier. Exact encodings, authenticated fields, key lifecycle, BLE background behavior, and recovery/unpairing behavior are not specified yet. No defense below should be considered implemented until verified in code and on-device.

Trust boundaries:

1. **Mac process boundary:** SSH client ↔ local SentryKey agent via `SSH_AUTH_SOCK`. Other local processes may attempt to connect to or impersonate the client.
2. **Device boundary:** Mac agent ↔ iPhone app over BLE. Radio traffic is observable, injectable, replayable, and disruptable by a nearby attacker.
3. **Pairing boundary:** QR data and fingerprint confirmation establish which Mac is trusted. The display, camera, and the user's comparison/confirmation are part of this boundary.
4. **iPhone security boundary:** untrusted request data enters the app; policy and Secure Enclave operations are intended to control signing.
5. **External boundary:** returned signatures are used by SSH and verified by remote servers. A compromised Mac can use signatures it legitimately obtains even though it cannot extract the private key.

## STRIDE analysis

| STRIDE category | Threat scenario and impact | Planned controls and verification |
|---|---|---|
| **Spoofing** | An attacker presents a fake Mac during pairing, substitutes QR data, or impersonates the local agent/client. The iPhone may pair with an attacker or sign requests the user attributes to another process. | Bind pairing to the Mac's public key and show a fingerprint for confirmation on both devices. Authenticate every channel message with session keys. Validate the local socket peer where supported and restrict socket permissions. Test QR substitution, wrong fingerprint, and unauthorized local clients. |
| **Tampering** | A nearby attacker or compromised Mac changes the host, key identifier, payload, policy fields, or response in transit. | Use authenticated encryption (AES-GCM) with unique nonces; authenticate all security-relevant request fields and enforce strict message schemas and size limits. Verify the SSH signature format and signed payload end to end. Test altered, truncated, malformed, and oversized messages. |
| **Repudiation** | A device owner or compromised endpoint disputes whether a request was approved, or an attacker edits/deletes local decision history. A hash chain alone does not prevent truncation or replacement. | Append decisions to a hash-chained, signed log as designed; record enough request context to explain the decision while minimizing sensitive data. Define signing-key protection and checkpoints/export if tamper evidence across app reinstall is required. Test edits, deletion, reordering, and truncation. Treat a local log as tamper-evident only within its stated storage and key assumptions. |
| **Information disclosure** | Malware reads credentials from the Mac; BLE observers learn request details; logs expose hostnames or sensitive signing context; pairing/session secrets leak. | Generate and use the private key in Secure Enclave without export. Use authenticated encryption for BLE; minimize and redact logs; avoid storing session secrets beyond their lifetime. Verify key attributes and that private key material is never serialized or logged. Note that the Mac still sees request metadata and can observe/use returned signatures. |
| **Denial of service** | Radio interference, BLE disconnects, repeated malformed requests, or an attacker flooding the agent/app prevents signing or drains device resources/battery. | Bound and validate input, rate-limit requests, use bounded timeouts/retries, and fail closed when channel state or freshness checks fail. Do not claim availability against radio jamming; test resource limits and recovery after disconnect. |
| **Elevation of privilege** | A compromised Mac abuses the agent as a signing oracle, forges host context, replays an approved request, or bypasses policy; a bug in request parsing/policy causes unauthorized signing. | Make the iPhone authoritative for approval; bind each request to the active session, key, payload, host context, nonce/counter, and freshness window; reject repeats and enforce per-host policy, session approval, proximity, and rate limits. Require Face ID for configured anomalies and use `biometryCurrentSet` key access control. Test stale/replayed requests, host changes, counter rollback, biometric changes, and policy bypass attempts. |

## Important residual risks

- A fully compromised Mac can request signatures and use signatures it receives. SentryKey protects key extraction; it cannot make a compromised Mac trustworthy. The phone-side policy and user-visible request context must limit this signing-oracle risk.
- Host identity is not trustworthy merely because the agent reports a hostname. The design must define how host context is authenticated or displayed, and what the SSH signature actually binds. User and policy decisions should not rely on unauthenticated host labels.
- BLE proximity is an imperfect signal and may be relayed. It should not serve as the sole authorization factor.
- QR confirmation depends on users comparing the right fingerprint on both screens; pairing UX and recovery/unpairing rules remain to be specified.
- A local signed/hash-chained log cannot prove completeness if an attacker can delete the whole log or control the signing environment. Persistence, key custody, and export/checkpoint strategy remain open.
- Malicious or faulty iOS/macOS software, Secure Enclave/OS compromise, physical coercion, radio jamming, and SSH server compromise are outside this design's protection.

## Status at J3

Added on 2026-12-13 (prompt P-031), from the code on `main` plus the simulator demo. The analysis above is unchanged; this section says where the design moved since J1 and what is implemented, with its tests. **Nothing has run on an iPhone**: the end-to-end path was exercised in the iOS simulator over loopback (`docs/SIMULATOR_DEMO.md`).

Design changes since J1, all recorded in `docs/ARCHITECTURE.md`:

- **Pairing** no longer relies on comparing fingerprints, which did not authenticate the phone's key (P-004). The QR code carries a one-time secret, and both sides prove they know it with an HMAC over the three public keys.
- **Approval:** Face ID on every signature, enforced by the Secure Enclave. No per-host policy, no session approval, no proximity factor, no automatic approval (P-005, P-013).
- **Host identity:** the phone verifies `session-bind@openssh.com` itself and identifies servers by host-key fingerprint. It never uses a host name from the Mac.
- **Assumption stated:** the Mac is not compromised at pairing time.

| STRIDE | What the code does today | Tests | Still open |
|---|---|---|---|
| Spoofing | Pairing authenticated by the QR secret (HMAC-SHA256). Handshake signed by both identity keys, checked against the keys recorded at pairing. Agent socket private to the user, peers of another user refused. | `SentryKeyProtocol` pairing and channel tests; `SimulatorLinkTests.doesNotPairWithAProgramThatDidNotSeeTheCode`; `AgentSocketTests` | Any local process of the same user can still use the agent socket (planned check of the client process, absent) |
| Tampering | AES-256-GCM on every message after the handshake, counter and timestamp authenticated; any failure closes the channel. Strict size and format checks on every parser. | Channel tests: altered, truncated, oversized, wrong key, wrong direction | Parsers not fuzzed |
| Repudiation | A signature history in the app, in memory | none | **Hash-chained log not written** (J4) |
| Information disclosure | SSH key in the Secure Enclave, never exported. Logs carry fingerprints and event kinds only. The lock-screen notification names neither server nor account. App snapshot hidden in the app switcher. | none automated | Console audit (red team T9.1); the Bluetooth test log keeps event names on disk |
| Denial of service | Bounded input everywhere, connection limits (agent 16, phone 4), prompt rate limit (5 per 60 s, then 120 s), request timeout (45 s) | Queue and socket tests | Radio jamming and the rate-limit lockout cannot be prevented (red team section 7, item 4) |
| Elevation of privilege | The phone signs only an SSH login for the verified session, refuses forwarded sessions, Ed25519 host keys only. Replayed requests and handshakes refused (counter, timestamp, nonce cache). Face ID enforced by the chip (`biometryCurrentSet`). | Approval checks and replay tests | Malware on the Mac can race a login the user is about to approve (accepted residual risk, `docs/ARCHITECTURE.md`). In simulator builds Face ID is checked by the app (P-027) |
