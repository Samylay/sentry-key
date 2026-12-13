# Contributing to SentryKey

These rules come from the project brief. They are part of the grade, so follow them on every change.

## Workflow

1. Never push directly to `main`. Work on a branch named `feature/...`, `fix/...` or `docs/...`.
2. Open a pull request and fill in the checklist from the template.
3. **A human teammate other than the author reviews and approves every merge.** Do it on GitHub, with a review (Approve, or comments) on the pull request: the brief grades the repository's review history, and a merge without a recorded review leaves no trace of it. When the author opened the pull request from your account, GitHub refuses the approval: leave a review comment instead.
4. Security-related code (crypto, pairing, policy, key storage) needs tests before it is merged.

## Using AI

**Allowed:** generating code, tests and docs; refactoring and explaining code; exploring unfamiliar APIs; drafting the threat model.

**Mandatory:**
- Log every prompt in [`docs/PROMPT_JOURNAL.md`](docs/PROMPT_JOURNAL.md), including ones whose output you threw away.
- Read and understand every line before committing it. Everyone must be able to explain the whole codebase at the oral.
- Test all security code.

**Forbidden:**
- Pasting secrets, private keys or real personal data into a prompt.
- Merging crypto code that has not been reviewed line by line.
- Adding a dependency that has not been vetted. AI tools sometimes invent package names, and attackers register them.
- Submitting work you cannot explain.

## Common pitfalls in AI-generated code

Check every AI-generated change for these:

- Hard-coded secrets or keys
- Outdated crypto: MD5, ECB mode, fixed IVs, non-cryptographic randomness
- Invented or unvetted dependencies
- Network input used without validating its format and size
- Logs that print tokens, keys, host names or locations
- "It compiles" is not "it's secure"

## Secret scanning

[Gitleaks](https://github.com/gitleaks/gitleaks) checks every change for hard-coded secrets, in two places:

- **On your machine, before each commit.** Install [pre-commit](https://pre-commit.com), then run `pre-commit install` once in this repository. A commit that contains a secret is refused.
- **On GitHub, on every pull request and on `main`.** The `gitleaks` workflow scans the full history and fails if it finds a secret.

If a scan fails, do not just delete the secret in a new commit: it stays in the history. Rotate the secret, record it in the prompt journal if it went through an AI tool, and tell the team.

If the finding is a false positive, add its fingerprint to a `.gitleaksignore` file and say why in the pull request. One kind is already handled in `.gitleaks.toml`: the CryptoKit type names `P256.Signing.PrivateKey` and `P256.KeyAgreement.PrivateKey`, which the scanner takes for secrets when they follow a property whose name contains "key". Keep that exception to exact type names.

## Tests in CI

The `swift-test` workflow runs `swift test` in `SentryKeyProtocol/` and `SentryKey-macOS/` on a macOS runner, on every pull request and on `main`. A pull request with a failing test is not merged.

It does not replace running the tests yourself before pushing, and it covers neither the iPhone app nor anything that needs a device: Bluetooth, the Secure Enclave and Face ID are checked by hand on the iPhone.

## Code scanning

The `code-scanning` workflow runs on every pull request, on `main`, and once a week:

| Check | What it reads | What it catches |
|---|---|---|
| **CodeQL** (`security-extended` queries) | All the Swift code: both packages, and the iPhone app built for a device and for the simulator | Security bugs in the code's data flow. Results go to the repository's Security › Code scanning page |
| **shellcheck** | Every tracked `*.sh` script | Quoting, word splitting and other shell mistakes |
| **actionlint** | The workflows in `.github/workflows/`, and shellcheck on their `run` blocks | Broken or unsafe workflow syntax |
| **No third-party dependency** (`.github/scripts/check-no-dependencies.sh`) | `Package.swift` files, the Xcode project, CocoaPods and Carthage files | A remote package, or its pins, added without the vetting CLAUDE.md requires |

The tools are pinned: CodeQL's action to a commit, shellcheck and actionlint to an image digest. To run the two linters on your machine, with Docker:

```bash
git ls-files -z '*.sh' | xargs -0 docker run --rm -v "$PWD:/mnt:ro" -w /mnt koalaman/shellcheck:v0.11.0
docker run --rm -v "$PWD:/repo:ro" -w /repo rhysd/actionlint:1.7.12
.github/scripts/check-no-dependencies.sh
```

A finding is fixed before merging, or explained in the pull request if it is a false positive.

## Commits

- Use short, imperative messages: `Add QR pairing screen`, `Fix nonce reuse in channel`.
- If AI generated a significant part of a commit, reference the prompt journal entry in the message, for example `(prompt P-012)`.
