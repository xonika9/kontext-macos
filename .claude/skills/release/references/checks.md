# Release checks

Run from the repository root:

```bash
scripts/release-checks.sh
git diff --check
```

`scripts/release-checks.sh` is the whole mandatory gate (use `scripts/release-checks.sh --guards-only` only for quick static hygiene and version/changelog checks, never as a substitute for the release gate). The full gate scans tracked and untracked non-ignored text files for key and token patterns, runs the release-script regression tests, builds, runs the test suite, verifies that all four version fields in `Kontext-Info.plist` and `KontextFinderSync-Info.plist` hold the same calendar version and that `CHANGELOG.md` has a section for it dated the same day, packages the application and the Finder extension, smoke-tests the packaged bundle including the single-instance guard, authenticated `kontext://run` handling and extension registration, and finally builds and verifies the release artifacts.

The gate builds and checks local artifacts; it never publishes or uploads them. SwiftPM may need the network to fetch dependencies and binary artifacts, especially on the first build. Installing missing scanner dependencies may also require the network.

Building the update metadata and verifying signatures read the private EdDSA key from the Keychain, and macOS may put an authorisation dialog on screen and wait. `scripts/release-metadata.sh` bounds `generate_appcast` and `sign_update` via `run_with_timeout` with `KONTEXT_KEYCHAIN_TIMEOUT_SECONDS` (positive integer, default `20`), so the gate fails fast with a timeout message instead of hanging. Answer the dialog with «Всегда разрешать» once, or raise `KONTEXT_KEYCHAIN_TIMEOUT_SECONDS` for that run; a timeout is a `BLOCKED` result, never a pass.

## Reading the result

The smoke test launches the packaged application in a fresh temporary `KONTEXT_DATA_DIR` alongside `KONTEXT_SMOKE_SKIP_REGISTRATION=1` (so it runs without quitting an installed `/Applications/Kontext.app`) and starts a second copy. It fails when a second instance stays alive, which is what protects the guarantee that only one menu bar icon can exist. It also checks that authenticated `kontext://run` commands create `Untitled.md` and `Untitled 2.md` without overwriting existing files, that a command with a wrong token creates nothing, and that the Finder extension registers with `pluginkit` and is unregistered again on exit. Full launch mode refuses to run against an installed `/Applications/Kontext.app` or `~/Applications/Kontext.app`; `KONTEXT_SMOKE_STATIC_ONLY=1` runs only static checks and works on installed copies.

The packaged application and its Finder extension are checked as one release: both plists must carry the same version, every Mach-O binary must be `arm64` only, the extension must import `_NSExtensionMain` and keep its sandbox entitlements after signing, and the bundle must contain no private tooling, Sparkle headers or SwiftPM resource bundles. The packaging script signs inner-to-outer without `--deep`; never replace that with a deep sign of the outer application.

Artifact verification fails when the update feed is not HTTPS, when `appcast.xml` does not describe the released version, when the download address does not match the release tag, when the EdDSA signature is missing or does not match the disk image, when `sign_update` is unavailable or times out, or when the checksums disagree.

By default, `scripts/verify-release-artifacts.sh` checks local `dist/release`, including the release notes. For publication verification, download the published disk image, `appcast.xml` and `SHA256SUMS` into a separate temporary directory, then run `scripts/verify-release-artifacts.sh <download-directory>`. This mode checks that three-file attachment set; it does not require a separate release-notes file. It never substitutes the local build for downloaded files.

## Documentation prose

Resolve the installed `humanizer-ru` skill and its bundled scanner from the live runtime, apply the skill to the final Russian documentation at documentation-level intensity, and run the scanner against the Russian documentation changed for this release, then confirm that `README.en.md` still states the same facts. Treat findings as evidence to review, never as permission to damage a fact, command, identifier, link or supported-behaviour claim. If scanner dependencies are missing, install them only in an ephemeral environment.

## When something is unavailable

Record the exact commands and their outcomes. If an executable, dependency, credential, network route or GitHub permission is missing, mark the gate `BLOCKED` and name the missing prerequisite. Never silently skip a check.
