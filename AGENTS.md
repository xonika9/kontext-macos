# Repository instructions

Native macOS 26 menu-bar app and Finder Sync extension built as a Swift Package.

## Sources of truth

- `README.md` is the end-user public front page (no maintainer-only material); keep `README.en.md` in step.
- `docs/RELEASING.md` owns release maintenance, update signing key storage, stale LaunchServices/PlugInKit registrations, failed-release recovery, and the Developer ID upgrade path.
- `DESIGN.md` owns menu-bar popover visual tokens, `420 × 500` geometry, and interaction rules; consult it before changing Settings or popover UI.
- `CONTRIBUTING.md` owns contributor environment, checks, and PR expectations; `SECURITY.md` owns vulnerability reporting; `CHANGELOG.md` owns user-visible release history.
- `Sources/Kontext/Resources/Kontext-Info.plist` owns the canonical version, `SUFeedURL`, and `SUPublicEDKey`; `Sources/KontextFinderSync/Resources/KontextFinderSync-Info.plist` owns the extension identity and matching version.
- `Sources/Kontext/Resources/{ru,en}.lproj/Localizable.strings` and `Sources/KontextFinderSync/Resources/{ru,en}.lproj/Localizable.strings` own user-visible strings for host and extension.

## Package layout

No Xcode project; keep `Package.swift` aligned with three production targets plus `KontextTests`:

- `KontextCore` — shared library compiled with `-application-extension` (linked into the sandboxed extension).
- `Kontext` — menu-bar host executable (`LSUIElement = true`) linking Sparkle with `@executable_path/../Frameworks` rpath.
- `KontextFinderSync` — Finder Sync extension executable compiled with `-application-extension`, linked against `FinderSync` and `AppKit` with `-Xlinker -e -Xlinker _NSExtensionMain`, and carrying no Sparkle linkage or rpath.

## Required contracts

- **No SwiftPM resources or `Bundle.module`.** Neither executable target declares `resources:`; `Package.swift` excludes resource directories and `scripts/package-app.sh` copies them explicitly. Never call `Bundle.module`; route localization through `KontextLocalization` with an explicit `Bundle` (`Bundle.main` in host, `Bundle(for: KontextFinderSync.self)` in extension). Keep complete Russian and English tables with identical key sets in both bundles (`LocalizationParityTests`).
- **Manual bundle assembly and inner-to-outer signing.** `scripts/package-app.sh` assembles `dist/Kontext.app` (with `Contents/PlugIns/KontextFinderSync.appex`), thins `Sparkle.framework` to `arm64`, strips local symbols, and signs inner-to-outer: Sparkle helpers (`XPCServices/*.xpc`, `Updater.app`, `Autoupdate`, preserving `--options runtime`) → `Sparkle.framework` → `KontextFinderSync.appex` with `--entitlements` → `Kontext.app`. Never pass `--deep` to `codesign --sign`: deep signing re-signs the extension and overwrites its sandbox entitlements. Verify with `codesign --verify --deep --strict`. Every Mach-O binary must be `arm64` only, the extension must import `_NSExtensionMain`, and the bundle must contain no Sparkle headers/modules, SwiftPM `.bundle` directories, or private files (`.claude`, `.agents`, `.git`, `AGENTS.md`, `CLAUDE.md`, `SKILL.md`).
- **Sandboxed extension boundary.** `KontextFinderSync` is sandboxed (`com.apple.security.app-sandbox = true`) with only the read-only `com.apple.security.temporary-exception.files.home-relative-path.read-only` exception for `/Library/Application Support/Kontext/`. Read shared config, `ipc.token`, and `Templates/` from the real user home via `KontextConstants` (`getpwuid`), never `FileManager.default.homeDirectoryForCurrentUser` (sandbox container). Only Copy Path runs in the extension (`NSPasteboard.general`); Open in VS Code and New File forward to the host via `EnclosingHost`-validated explicit `withApplicationAt:` dispatch — never untargeted `NSWorkspace.shared.open(url)`, which leaks `ipc.token`. No `NSAppleScript` or shell scripts in the extension. Never mark `KontextFinderSync` `@MainActor` or call `MainActor.assumeIsolated` in `FIFinderSync` overrides: macOS invokes them on XPC background queues where Swift 6 main-actor assertions crash with `SIGTRAP`; guard mutable state with a lock. Build menus only from XPC-safe `NSMenuItem` fields (`title`, `image`, `tag`, `@objc` action selector, `submenu`) bound to originating snapshots via `FinderMenuContextStore` — never `representedObject`, closures, or shared `lastMenuKind`/`lastTemplatesSnapshot`. Sidebar menus return `nil`.
- **Full-path selection semantics.** Re-read `selectedItemURLs()` and `targetedURL()` in each action handler instead of caching them at menu creation. Copy Path copies the full POSIX path of every selected item including its own name (one per line), or the open folder's path when selection is empty. Resolve a creation directory as the parent folder for a clicked file, the clicked folder itself for a folder, the open folder for empty background, the first selected item's rule when several items are selected, and `nil` when target kind cannot be determined (never fall back to parent).
- **Shared configuration and IPC.** Host and extension share `~/Library/Application Support/Kontext/` (`0700`): `config.json` (`0600`, exclusive atomic temp+rename, refusing to overwrite a newer `schemaVersion`, then posting distributed `dev.gotacat.Kontext.configDidChange`), `ipc.token` (32 random bytes as hex, `0600`, created on demand), and `Templates/`. The extension caches config by `(mtime, size, inode)` and retains the last valid config on transient parse errors. Forwarded actions use `kontext://run?action=…&token=…&target=…` (optional `template=…`); the host accepts a command only when the token matches `ipc.token` in constant-time comparison, the action is known, there are no duplicate `action`/`token`/`template` keys, targets are absolute paths without `..` or NUL bytes, the URL stays within 256 KiB (enforced before parsing, buffering, or queueing), targets exist on disk, and a New File destination is an existing directory. Never weaken these checks. Install the `GURL` Apple Event handler before claiming the single-instance lock, and keep Settings UI in an `NSPopover` managed by `AppDelegate` (no SwiftUI `WindowGroup` intercepting URL events).
- **Single instance.** Claim the session with a whole-file advisory `flock` lock keyed by bundle ID at `<support-dir>/<bundle-id>.instance.lock` (`0600` owned regular file, default `~/Library/Application Support/Kontext/`), taken in `Sources/Kontext/main.swift` before any UI, delegate, or network client exists. For isolated host runs, `KONTEXT_DATA_DIR` (validated absolute, non-root, NUL-free path; invalid values fall back to default) redirects host-only data, lock, `ipc.token`, `pending-urls/`, `config.json`, and `Templates/` and scopes the distributed instance notifications without affecting `KontextFinderSync`, which stays anchored to the real user home via `getpwuid`. A secondary instance writes captured `kontext://` URLs to `0600` files under `<support-dir>/pending-urls/` (`0700`), signals the primary with a payload-free `DistributedNotificationCenter` notification (never placing the token in `userInfo`), asks the primary to show Settings, and exits `0` without creating a status item. Never identify instances by process name or terminate another process.
- **Version parity across both plists.** `CFBundleShortVersionString` and `CFBundleVersion` in both `Kontext-Info.plist` and `KontextFinderSync-Info.plist` must hold the same strictly increasing calendar version `YY.M.D.N`. `scripts/release-metadata.sh` enforces this with `require_calendar_version`, `require_matching_extension_version`, `require_strictly_increasing_version` (checked against local `v*` tags by `scripts/release-checks.sh` and `scripts/build-release-artifacts.sh`), and `extract_release_notes`; `CHANGELOG.md` requires a non-empty `## <version> — <YYYY-MM-DD>` section with the version's UTC date. Published versions are immutable: never reuse, move, or overwrite a released tag, release, or artifact; fix with a new version.
- **Updates.** Updating stays on Sparkle: HTTPS `SUFeedURL` resolving to the latest `appcast.xml`, `SUPublicEDKey` in the host plist, and the private EdDSA key in the login Keychain (`ed25519` item) only — never in the repo, artifacts, logs, or shipped app. Keep `SUEnableAutomaticChecks = true`, `SUAutomaticallyUpdate = false`, and `SUScheduledCheckInterval = 86400`. Release scripts wrap Keychain-backed Sparkle `generate_appcast` and `sign_update` calls in `run_with_timeout` (`KONTEXT_KEYCHAIN_TIMEOUT_SECONDS`, default `20`, terminating the child process group on timeout) so unattended runs fail fast instead of hanging on a Keychain prompt. On launch the host re-registers the Finder extension (`lsregister -f`, `pluginkit -a`, `pluginkit -e use -i dev.gotacat.Kontext.FinderSync`) when the last registered version or bundle path differs from the current copy (without persisting a marker for `/Volumes/` or `/AppTranslocation/`); `KONTEXT_SMOKE_SKIP_REGISTRATION=1` skips registration and must stay supported for smoke tests and dev copies.
- **Privacy.** No telemetry and no network traffic besides optional Sparkle update checks. File paths, file names, template contents, and the IPC token must never reach logs, diagnostics, error strings, or the update channel. Copy Path writes to the pasteboard only on an explicit user action.

## Releases

`.claude/skills/release` is the canonical private release skill (`.agents/skills/release` is a repo-relative symlink for Codex); never bundle it into the app. Publication is a separate, explicitly authorized step (`docs/RELEASING.md`); every release must attach `appcast.xml`.

## Public repository

This repository is public: keep maintainer-only material out of `README.md` and never commit local absolute paths. Align community files (`LICENSE`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `.github/`) with an owner-designated reference repo; if none is documented, ask before changing policy.

## Validation

Baseline after code changes (target one test with `swift test --filter <TestName>`):

```sh
swift build
swift test
```

After changing release scripts or their tests:

```sh
python3 scripts/test-release-scripts.py
```

Version parity and changelog section check (zsh):

```sh
zsh -c 'source scripts/release-metadata.sh; require_calendar_version; require_matching_extension_version; extract_release_notes >/dev/null'
```

After changing packaging, resources, metadata, or the extension:

```sh
scripts/package-app.sh
scripts/smoke-test-app.sh dist/Kontext.app
```

`scripts/package-app.sh` replaces ignored `dist/Kontext.app` and runs static checks (`KONTEXT_SMOKE_STATIC_ONLY=1 scripts/smoke-test-app.sh <app>`). Full smoke mode launches the packaged copy in a fresh temporary `KONTEXT_DATA_DIR` (alongside `KONTEXT_SMOKE_SKIP_REGISTRATION=1`) so it runs without quitting `/Applications/Kontext.app`, cleans up the temp directory on exit, and still refuses `/Applications/Kontext.app` and `~/Applications/Kontext.app`; use `KONTEXT_SMOKE_STATIC_ONLY=1` for installed copies. Static release guards without version monotonicity, build, or smoke: `scripts/release-checks.sh --guards-only`. Full release gate: `scripts/release-checks.sh` (forces full smoke mode).

No automated UI test suite: visually inspect affected Finder menu and Settings flows, and confirm the live Finder right-click menu after installing a packaged copy.

<!-- x9-context-files-generator:execution:start -->
## Execution discipline

Shared defaults from the `x9-context-files-generator` template. Repository-specific instructions outside this block take precedence. Local contains optional pointers to existing project resources.

- Use the project's existing verification tools. Do not build a separate acceptance framework merely to verify a routine change.
- After a check fails, run the failing check and checks affected by its fix. Repeat a previously passing check when the change could invalidate its result or the project requires a fresh run.
- Keep code comments focused on non-obvious reasons, invariants, and workarounds. Preserve license notices and useful API documentation; avoid narrating the code.
<!-- x9-context-files-generator:execution:end -->

<!-- x9-context-files-generator:sources-of-truth:start -->
## Sources of truth and decisions

Shared defaults from the `x9-context-files-generator` template. Repository-specific instructions outside this block take precedence. Local contains optional pointers to existing project resources.

- Use the repository's existing source for each relevant fact; link to it instead of maintaining a competing copy. Follow explicit project rules when sources disagree.
- Distinguish proposals, accepted decisions, and historical evidence. Do not present an inference or an unapproved proposal as an accepted project decision.
- Read sources relevant to the current task. Do not create a work registry, decision log, or status document merely to satisfy this block.
<!-- x9-context-files-generator:sources-of-truth:end -->

<!-- x9-context-files-generator:documentation:start -->
## Documentation discipline

Shared defaults from the `x9-context-files-generator` template. Repository-specific instructions outside this block take precedence. Local contains optional pointers to existing project resources.

- Update current documentation affected by a change. Preserve historical plans and research as historical evidence rather than silently rewriting them to describe the present.
- Keep setup and verification procedures in their existing scripts or documentation, with concise entry points in README or agent instructions where useful.
- Keep current work status in its existing home; do not maintain competing status summaries across documents.
- For documentation-only changes, run the applicable documentation checks and inspect changed repository-relative links. Run code checks when the change affects what they verify.
- Use a tool's configured artifact location instead of creating a parallel directory.
<!-- x9-context-files-generator:documentation:end -->

<!-- x9-context-files-generator:compound-engineering:start -->
## Compound Engineering

Shared overrides from the `x9-context-files-generator` template. Explicit user and repository instructions take precedence. Local records existing project facts and scoped delegations; project-specific workflow rules belong outside this block.

These rules bind every Compound Engineering executor that plans or implements a delivery stage and take precedence over skill defaults. The acceptance lead is the user or an agent or role the user has explicitly authorized to accept this work. This block neither requires a CTO nor creates another project role.

- Any work, including review, planning, and implementation, may use a model from another provider configured in this environment and give it the private-repository content the work needs, without separate confirmation. Inside T3 Code, launch such a worker through T3 `delegate_task`, not through a skill's own launcher such as `ce-work` cross-model execution, so the user can see and stop it in the app.
- Multi-model work (Bake-off candidates, oracle panels, cross-model review) follows the active model-routing configuration (`~/.agents/models.md` and `~/.agents/models.json`, with repository `.x9-models.json` and `.x9-cto.json` overrides) unless the user asks otherwise.
- Unless the user explicitly authorizes a different shipping path, shipping for a delivery stage ends at local commits in the authorized checkout: do not push, open or update a pull request, merge, babysit, or write to a tracker. This is the project-defined shipping process for standalone `ce-work` and an explicit `commit only` override for interactive `ce-debug` runs within the stage. Publication after acceptance follows the user's explicit grant and repository instructions; without one, the owner publishes after acceptance.
- For any paid external action in a delivery stage, stay within the approved target, actions, attempt count, and budget; if a previous attempt's outcome is unknown, reconcile it through read-only status or receipts before considering another attempt rather than risking a duplicate paid action.
- Before planning, implementing, verifying, accepting, simplifying, reviewing, or retrying a paid action for a delivery stage with `ce-*` skills (`ce-plan`, `ce-work`, `ce-debug`, `ce-simplify-code`, `ce-code-review`), read `.agents/policies/compound-engineering.md` (and re-read it if compacted) — it owns stage Verification Contracts, depth assessment, per-unit fresh subagent commits, acceptance, simplify/review sequencing, and departures. If the file is missing or unreadable, stop only the dependent stage work and report it.
<!-- x9-context-files-generator:compound-engineering:end -->
