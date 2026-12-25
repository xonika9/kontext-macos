# Contributing

Thanks for looking. This is a small, deliberately narrow Finder utility: it
adds a few context-menu actions on files and folders and does nothing else. The
most useful contributions are bug reports with a reproduction, compatibility
findings, and focused fixes.

## Environment

- macOS 26 or newer, Apple Silicon;
- Xcode 26 with Swift 6.2 or newer.

The project is a Swift Package with no Xcode project file. Open `Package.swift`
through File → Open in Xcode, or work from the command line.

## Checks

Run these after any code change:

```sh
swift build
swift test
```

After changing release scripts or their regression tests:

```sh
python3 scripts/test-release-scripts.py
scripts/release-checks.sh --guards-only
```

`scripts/release-checks.sh --guards-only` runs the static hygiene scan and
version/changelog metadata checks without version monotonicity, building, or
smoke tests.

After changing packaging, bundled resources or application metadata:

```sh
scripts/package-app.sh
KONTEXT_SMOKE_STATIC_ONLY=1 scripts/smoke-test-app.sh dist/Kontext.app
scripts/smoke-test-app.sh dist/Kontext.app
```

`scripts/package-app.sh` replaces the ignored `dist/Kontext.app` artifact and
already runs the static smoke checks. The full smoke test launches that copy in
a fresh temporary `KONTEXT_DATA_DIR` (cleaned up on exit) alongside
`KONTEXT_SMOKE_SKIP_REGISTRATION=1`, so it runs without quitting an installed
`/Applications/Kontext.app`, never re-registers its extension over the installed
one, and still refuses to run against `/Applications/Kontext.app` or
`~/Applications/Kontext.app`. It verifies the single-instance lock,
authenticated `kontext://run` handling, and staged extension registration
(unregistering it again on exit).

There is no automated UI test suite. Inspect affected Finder menu and Settings
flows visually when you change the interface, and check the live Finder
right-click menu after installing a packaged copy.

## Contracts that must not regress

These are load-bearing. A change that weakens one of them will not be merged
without a very good reason stated in the pull request.

- **Full-path copying.** Copy Path copies the full path of every selected item,
  including its own name, one per line, and the open folder's path for empty
  background. Selection is re-read in each action handler rather than cached
  from menu creation, and sidebar menus return no Kontext items.
- **Sandboxed extension boundary.** The Finder extension stays sandboxed with
  only the read-only exception for `/Library/Application Support/Kontext/`. It
  performs only Copy Path directly; Open in VS Code and New File are forwarded
  to the host app through token-authenticated `kontext://run` URLs. The
  extension never runs `NSAppleScript` or shell scripts.
- **IPC authentication and path validation.** `kontext://run` commands require
  the 32-byte token from `ipc.token`, compared in constant time. Targets must
  be absolute paths without `..`, URLs stay within 256 KB, a New File
  destination must be an existing directory, and missing or wrong tokens are
  rejected without side effects.
- **Shared configuration.** The host writes `config.json` atomically and posts
  the distributed reload notification; the extension caches it by
  `(mtime, size, inode)` and keeps the last valid configuration on transient
  parse errors. Changes apply in Finder without a restart.
- **Single instance.** The claim is an advisory file lock keyed by the bundle
  identifier, taken in `Sources/Kontext/main.swift` before the delegate exists.
  Instances are never identified by process name, and another process is never
  terminated. A secondary copy forwards any pending URL and exits.
- **Localization.** All user-visible text exists in Russian and English in both
  the host and extension `.lproj` bundles, with matching key sets. Localization
  always goes through an explicit `Bundle` (`Bundle.main` in the host,
  `Bundle(for: KontextFinderSync.self)` in the extension) — never
  `Bundle.module`.
- **Version parity.** `CFBundleShortVersionString` and `CFBundleVersion` hold
  the same calendar version `YY.M.D.N` in both `Kontext-Info.plist` and
  `KontextFinderSync-Info.plist`. Change all four values together.
- **Updates.** Updating stays on Sparkle, the feed stays HTTPS,
  `SUPublicEDKey` stays in the host plist, and the private EdDSA key stays in
  the Keychain only.
- **Packaging and signing.** The bundle is assembled by
  `scripts/package-app.sh`. When you add or change a bundled resource, update
  `Package.swift`, that script and the static checks in
  `scripts/smoke-test-app.sh`. Sign inner-to-outer and never pass `--deep` to
  `codesign --sign`: deep signing overwrites the extension's sandbox
  entitlements.
- **No leaks.** The shipped bundle contains no private tooling (`.claude`,
  `.agents`, `AGENTS.md`, `CLAUDE.md`, `SKILL.md`), Sparkle headers, SwiftPM
  resource bundles or secret material. File paths, file contents, templates and
  the IPC token never reach logs, diagnostics or error text.

`AGENTS.md` holds the full set; `DESIGN.md` owns the visual, interaction and
wording constraints.

## Pull requests

- Work from `main` and keep the change focused; unrelated cleanup makes review
  harder and gets asked out.
- Match the surrounding code: naming, comment density, and the existing
  idioms.
- Add or extend tests for behavior you change. The suite is fast; there is no
  excuse for skipping it.
- Describe what you verified and what you did not. An honest gap is fine; a
  claim that does not hold is not.
- Bufer, Kontext and Rusifikator share one design system. When you change a
  shared file or the family section of `DESIGN.md`, say so, so the siblings can
  follow.
- User-visible changes belong in the `Unreleased` section of `CHANGELOG.md`.

Releases are cut by the maintainer; see [docs/RELEASING.md](docs/RELEASING.md).

## Security

Do not report vulnerabilities, leaked credentials or anything containing
private data through a public issue or pull request. Follow
[SECURITY.md](SECURITY.md) instead.
