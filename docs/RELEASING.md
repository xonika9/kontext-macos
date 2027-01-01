# Releasing

This document is for the maintainer. It covers how a version is cut, how the
update channel is kept working, where the signing key lives, how to recover
from a release that went wrong, and what changes when a Developer ID appears.

## Version numbers

Releases use calendar versions `YY.M.D.N`, for example `26.12.17.1`: the release
date in UTC without leading zeros in month and day, then the number
of the release that day, starting at 1. The number says nothing about
compatibility; incompatible changes are described in the changelog.

The host application and the Finder extension ship in one release and must
present the same version to LaunchServices, PlugInKit and Sparkle. All four
fields hold the same value:

- `CFBundleShortVersionString` and `CFBundleVersion` in
  `Sources/Kontext/Resources/Kontext-Info.plist`;
- `CFBundleShortVersionString` and `CFBundleVersion` in
  `Sources/KontextFinderSync/Resources/KontextFinderSync-Info.plist`.

The version must strictly increase from release to release: a version that does
not increase is invisible to installed copies. After fetching the public tags
(`git fetch --tags`), `scripts/next-version.sh` prints the next one and refuses
to emit a version that does not strictly exceed every existing local `vYY.M.D.N`
release tag. `scripts/release-metadata.sh` rejects a non-calendar version, any
disagreement between the host and extension plists, and a missing, empty or
misdated `CHANGELOG.md` section; `scripts/release-checks.sh` and
`scripts/build-release-artifacts.sh` also verify before building that the
`v<version>` tag does not already exist and strictly exceeds the highest local
calendar tag. Because this check inspects local git tags, run `git fetch --tags`
before preparing a release so local tags are up to date.

## Scripts

These scripts build and check local artifacts; none publishes or uploads them.
SwiftPM may need the network to fetch dependencies and binary artifacts,
especially on the first build.

```sh
scripts/release-checks.sh                # the whole mandatory gate
scripts/release-checks.sh --guards-only  # static hygiene and version/changelog checks only
scripts/build-release-artifacts.sh       # dmg, appcast.xml, checksums, notes
scripts/verify-release-artifacts.sh      # verify what was built
scripts/next-version.sh                  # the next calendar version
```

`scripts/release-checks.sh --guards-only` runs the static hygiene scan and
version/changelog metadata checks without version monotonicity, release-script
tests, building, or smoke tests. The full `scripts/release-checks.sh` gate scans
tracked and untracked non-ignored text files for key, token and local home-path
patterns, runs the release-script regression tests, checks the calendar version,
parity across both plists, strict monotonic increase against local git tags and
the dated `CHANGELOG.md` section, then builds, runs the test suite, packages the
application and extension, smoke-tests the bundle including the single-instance
guard, authenticated `kontext://run` handling and extension registration, and
finally builds and verifies the release artifacts.

`scripts/package-app.sh` builds release binaries, assembles `dist/Kontext.app`
with `Contents/PlugIns/KontextFinderSync.appex`, thins `Sparkle.framework` to
`arm64`, removes Sparkle headers and modules, strips local symbols, copies the
plists and localization bundles explicitly, and signs the bundle inner-to-outer
without `--deep`: Sparkle helpers (preserving `--options runtime` and
`--preserve-metadata=entitlements` on `XPCServices/*.xpc`, `Updater.app` and
`Autoupdate`) and framework first, then
the extension with its sandbox entitlements, then the host app. Deep-signing
the host would re-sign the extension and overwrite its entitlements. The script
finishes with `codesign --verify --deep --strict` and the static bundle checks.

`scripts/smoke-test-app.sh` runs the static checks by default and then launches
the packaged copy in a fresh temporary `KONTEXT_DATA_DIR` (cleaned up on exit)
alongside `KONTEXT_SMOKE_SKIP_REGISTRATION=1`, so it runs without quitting
`/Applications/Kontext.app` and never touches the user's real
`~/Library/Application Support/Kontext/` data. It verifies that a second copy
exits, checks that `ipc.token` is an owned `0600` regular file, dispatches
authenticated `kontext://run` commands directly to the tested bundle over stdin
(never passing the token in process arguments) to create `Untitled.md` and
`Untitled 2.md` and reject a bad token, and registers the extension with
`pluginkit` before unregistering it again on exit. Full launch mode still
refuses to run against an installed `/Applications/Kontext.app` or
`~/Applications/Kontext.app` so cleanup cannot unregister an installed copy;
`KONTEXT_SMOKE_STATIC_ONLY=1` stops after the static checks without launching
anything and still works on installed copies:

```sh
KONTEXT_SMOKE_STATIC_ONLY=1 scripts/smoke-test-app.sh dist/Kontext.app
```

`KONTEXT_DATA_DIR` (a validated absolute, non-root, NUL-free path; invalid
values fall back to default) redirects host-only data, the session lock,
`ipc.token`, `pending-urls/`, `config.json` and `Templates/`, and scopes
distributed instance notifications without affecting `KontextFinderSync`, which
stays anchored to the real user home via `getpwuid_r`.
`KONTEXT_SMOKE_SKIP_REGISTRATION=1` skips automatic extension registration and
can also be used when launching a development copy by hand.

`scripts/build-release-artifacts.sh` builds and verifies all four artifacts
(`Kontext-<version>.dmg`, `appcast.xml`, `SHA256SUMS`, `RELEASE_NOTES.md`) in a
sibling temporary staging directory before swapping them into `dist/release`, so
a failure at any stage leaves the last verified `dist/release` intact.
`scripts/make-dmg.sh` checks required tools, host and extension version parity
in `dist/Kontext.app`, and `KONTEXT_SMOKE_STATIC_ONLY=1` static bundle integrity
before creating a disk image.

Regression tests for the release guards run without building the application,
accessing the Keychain or publishing anything:

```sh
python3 scripts/test-release-scripts.py
```

### The Keychain timeout

Building the update metadata and verifying signatures reads the private EdDSA
key from the login Keychain through Sparkle's `generate_appcast` and
`sign_update`, and macOS may put an authorization dialog on screen and wait. An
unattended gate would otherwise look like it hangs with no output.

`scripts/release-metadata.sh` wraps those tools in `run_with_timeout`, controlled
by `KONTEXT_KEYCHAIN_TIMEOUT_SECONDS` (a positive integer, default `20`). When
the timeout expires the whole process group is terminated and the command ends
with a non-zero status (`124`) and a message that macOS Keychain may be waiting
for interactive approval; a headless run therefore fails cleanly instead of
hanging. To let a real release pass, answer the Keychain dialog once with
«Всегда разрешать», or raise the timeout for that run:

```sh
KONTEXT_KEYCHAIN_TIMEOUT_SECONDS=120 scripts/release-checks.sh
```

A timeout exit is a blocker, not a passing check. Never treat it as a success or
silently skip the signing step.

## Development copies and stale registrations

LaunchServices and PlugInKit remember every copy of `Kontext.app` they have
seen. A development copy in `dist/Kontext.app` and the installed
`/Applications/Kontext.app` share the bundle identifiers `dev.gotacat.Kontext`
and `dev.gotacat.Kontext.FinderSync`, so Finder can show the extension of a
stale or deleted copy, or duplicate items after a rebuild. Remove the old
registration with `lsregister -u` and `pluginkit -r`, then register the copy you
actually want to use:

```sh
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
pluginkit -r "dist/Kontext.app/Contents/PlugIns/KontextFinderSync.appex"
"$lsregister" -u "dist/Kontext.app"
"$lsregister" -f "/Applications/Kontext.app"
pluginkit -a "/Applications/Kontext.app/Contents/PlugIns/KontextFinderSync.appex"
pluginkit -e use -i dev.gotacat.Kontext.FinderSync
```

`lsregister -u <path>` removes that copy from the LaunchServices database and
`pluginkit -r <path>` removes its extension registration. Run both against the
copy you want Finder to forget. LaunchServices and PlugInKit ignore bundles
inside dot-prefixed directories, so keep a development copy in a normal
directory such as `dist/`, not under a hidden folder. The Settings popover can
also re-register the running copy ("Reload" / «Переустановить») and reports the
extension status.

## Cutting a version

1. Record the changes in the `Unreleased` section of `CHANGELOG.md`.
2. Fetch the public tags (`git fetch --tags`) and take the version from
   `scripts/next-version.sh`.
3. Set it in both fields of both `Kontext-Info.plist` and
   `KontextFinderSync-Info.plist`: all four values must hold the same version.
4. Move the `Unreleased` content into a dated section
   `## <version> — <YYYY-MM-DD>` with the same date as the version, and leave
   an empty `Unreleased` template with `Главное`, `Установка и обновление`,
   `Совместимость` and `Несовместимые изменения`.
5. Run `scripts/release-checks.sh`.
6. Create a draft release tagged `v<version>` at the release commit.
   Attach `Kontext-<version>.dmg`, `appcast.xml` and `SHA256SUMS`. Verify that
   all three uploads completed before publishing the draft. A failed upload
   leaves the release in draft state and the previous feed in service.
7. Download those three published attachments into a separate temporary
   directory, then run `scripts/verify-release-artifacts.sh <download-directory>`.
   The default invocation checks local `dist/release`, which cannot prove that
   the published files are correct. A downloaded set does not need
   `RELEASE_NOTES.md`; local preparation still requires it. Missing
   `sign_update` or a Keychain timeout blocks verification instead of skipping
   the signature check.

`appcast.xml` must be attached to **every** release. The feed address resolves
to the newest release, so a release published without it breaks updating for
every installed copy.

The repository-local `release` skill (`.claude/skills/release`, mirrored for
Codex through `.agents/skills/release`) drives this whole cycle. It is private
tooling and never ships inside the application.

## The update signing key

The private EdDSA key lives in the current user's login Keychain, in an entry
named `ed25519` created by Sparkle's `generate_keys`. It signs the release disk
image and records `sparkle:edSignature` in `appcast.xml`; only the host
application (`Kontext`) links Sparkle and verifies updates against the public
half, which ships as `SUPublicEDKey` in
`Sources/Kontext/Resources/Kontext-Info.plist`. The Finder extension
(`KontextFinderSync`) carries no Sparkle linkage, no `SUPublicEDKey` and no
update-signing key pair. This EdDSA key pair is separate from macOS code signing
(ad-hoc today, or Developer ID later), which signs both the host app and the
embedded extension. The private key must never appear in the repository, the
artifacts, the logs or the shipped application.

Back it up by copying the `ed25519` Keychain item to a backup Keychain kept
outside the repository; never export it to a file. The public half can be
printed at any time:

```sh
.build/artifacts/sparkle/Sparkle/bin/generate_keys -p
```

Losing the private key cannot be repaired through an update: it would take a
new version carrying a new `SUPublicEDKey`, installed by hand by everyone.

## Checking metadata on its own

The version and changelog helpers can be exercised without building anything.
The script uses zsh features, so source it from zsh:

```sh
zsh -c 'source scripts/release-metadata.sh; require_calendar_version; require_matching_extension_version; extract_release_notes >/dev/null'
```

A pass means the calendar version is valid, all four version fields in both
plists agree, and `CHANGELOG.md` contains exactly one non-empty section for
that version dated the same day.

## When a release fails

A published version is immutable. Tags, releases and artifacts are never reused,
moved or overwritten; a mistake is corrected by the next version.

- **Artifacts broke, nothing is published yet.** Delete `dist/release`, fix the
  cause, run `scripts/release-checks.sh` again.
- **The Keychain prompt timed out or signing is blocked.** This is a blocker for
  the gate. Answer the dialog or increase `KONTEXT_KEYCHAIN_TIMEOUT_SECONDS`,
  then rerun the failed check; do not bypass `generate_appcast` or
  `sign_update`.
- **Published, and the application is unusable.** Ship the next patch version
  the normal way. Its `appcast.xml` becomes current immediately, because the
  feed always points at the newest release.
- **Published without `appcast.xml`.** Updating is broken for every installed
  copy. Ship the next version the normal way with `appcast.xml` attached; never
  amend the already-published release.
- **The signing key is lost.** See above: a new version with a new public key,
  installed manually.
- **Finder shows stale menu items or no Kontext items after moving a copy.**
  Remove the stale LaunchServices and PlugInKit registrations as described under
  [Development copies and stale registrations](#development-copies-and-stale-registrations),
  then enable the extension in System Settings if needed.

## If a Developer ID appears

Three changes, none of which breaks installed copies:

1. in `scripts/package-app.sh`, replace `--sign -` with a "Developer ID
   Application" certificate and `--options runtime`; keep signing inner-to-outer
   without `--deep` so the extension keeps its sandbox entitlements;
2. add notarization (`notarytool`) and `stapler` for the finished `.dmg` to the
   release process;
3. leave the EdDSA signature alone — Sparkle checks both, and the key and the
   certificate must not change at the same time.

After that the manual unblocking steps can be dropped from the README.
