# Repository instructions

This is a native macOS 26 menu-bar application and Finder Sync extension built as a Swift Package.

## Sources of truth

- `README.md` is the public front page: what Kontext adds to Finder, installation including the first-launch Gatekeeper unblock and enabling the Finder extension, Settings, custom templates, updating, the limits of a build without Developer ID, and privacy. It is written for the person who installs the application, not for the maintainer. `README.en.md` is its English translation and must stay in step with it.
- `docs/RELEASING.md` owns release maintenance: version numbering, the release scripts, storage of the update signing key, stale LaunchServices and PlugInKit registrations, preparing the next version, recovery from a failed release, and the Developer ID upgrade path.
- `CONTRIBUTING.md` owns the contributor-facing environment, checks and pull request expectations; `SECURITY.md` owns vulnerability reporting and scope.
- `CHANGELOG.md` owns the user-visible history of released versions.
- `Sources/Kontext/Resources/Kontext-Info.plist` owns the canonical version, the update feed address and the update signing public key. `Sources/KontextFinderSync/Resources/KontextFinderSync-Info.plist` owns the Finder extension identity and must carry the same version.
- `Sources/Kontext/Resources/{ru,en}.lproj/Localizable.strings` and `Sources/KontextFinderSync/Resources/{ru,en}.lproj/Localizable.strings` own the user-visible strings of the host app and the extension.

## Package layout

The package has three production targets plus the `KontextTests` test target:

- `KontextCore` — shared library with the action registry, config store, IPC token store, selection resolver, URL codec, template catalog and localization helpers. It is compiled with `-application-extension` because it is linked into the sandboxed extension.
- `Kontext` — the menu-bar host executable (`LSUIElement = true`). It links Sparkle with the `@executable_path/../Frameworks` rpath.
- `KontextFinderSync` — the Finder Sync extension executable compiled with `-application-extension` and linked against `FinderSync` and `AppKit` with `-Xlinker -e -Xlinker _NSExtensionMain`; it has no Sparkle rpath.

There is no Xcode project. Keep `Package.swift` settings aligned with this layout.

## Required contracts

- **No SwiftPM resources or `Bundle.module`.** Neither executable target declares `resources:`. Resource directories are excluded in `Package.swift` and copied explicitly by `scripts/package-app.sh`. Never call `Bundle.module`; localization always goes through `KontextLocalization` with an explicit `Bundle` (`Bundle.main` in the host, `Bundle(for: KontextFinderSync.self)` in the extension). Keep complete Russian and English string tables with identical key sets in both bundles; `LocalizationParityTests` enforces this.
- **Manual bundle assembly and inner-to-outer signing.** `scripts/package-app.sh` builds release binaries, assembles `dist/Kontext.app` with `Contents/PlugIns/KontextFinderSync.appex`, thins `Sparkle.framework` to `arm64`, removes Sparkle headers and modules, strips local symbols, copies plists and localization bundles explicitly, and signs inner-to-outer: Sparkle XPC services, `Updater.app` and `Autoupdate` → `Sparkle.framework` → `KontextFinderSync.appex` with `--entitlements` → `Kontext.app`. Never pass `--deep` to `codesign --sign`: a deep sign of the outer app re-signs the extension and overwrites its sandbox entitlements. Verify with `codesign --verify --deep --strict`. Every Mach-O binary must be `arm64` only, the extension must import `_NSExtensionMain`, and the bundle must contain no Sparkle headers, SwiftPM `.bundle` directories or private files (`.claude`, `.agents`, `AGENTS.md`, `CLAUDE.md`, `SKILL.md`).
- **Sandboxed extension boundary.** `KontextFinderSync` is sandboxed (`com.apple.security.app-sandbox = true`) with the read-only `com.apple.security.temporary-exception.files.home-relative-path.read-only` exception for `/Library/Application Support/Kontext/`. It reads shared config, `ipc.token` and `Templates/` from the real user home through `KontextConstants` (which resolves the home directory with `getpwuid`), never through `FileManager.default.homeDirectoryForCurrentUser`, which points into the sandbox container. Only Copy Path runs inside the extension, writing directly to `NSPasteboard.general`; Open in VS Code and New File are forwarded to the host app. Do not use `NSAppleScript` or shell scripts in the extension. Never mark `KontextFinderSync` `@MainActor` or call `MainActor.assumeIsolated` inside `FIFinderSync` overrides: macOS instantiates and invokes `FIFinderSync` on XPC background queues, where Swift 6 main-actor assertions crash the extension with `SIGTRAP`. Guard mutable extension state with a lock instead. Build menus only from XPC-safe `NSMenuItem` fields (`title`, `image`, `tag`, `@objc` action selector, `submenu`), never `representedObject` or closures. Sidebar menus return `nil`.
- **Full-path selection semantics.** Re-read `selectedItemURLs()` and `targetedURL()` in each action handler instead of caching them from menu creation. Copy Path copies the full POSIX path of every selected item including its own name, one path per line, and the open folder's path when the selection is empty. Resolve a creation directory as the parent folder for a clicked file, the clicked folder itself for a folder, the open folder for empty background, and the first selected item's rule when several items are selected.
- **Shared configuration and IPC.** Host and extension share `~/Library/Application Support/Kontext/`: `config.json` (the host writes atomically via a temp file and rename, then posts the distributed `dev.gotacat.Kontext.configDidChange` notification), `ipc.token` (32 random bytes as hex, permissions `0600`, created on demand) and `Templates/`. The extension caches config by `(mtime, size, inode)` and keeps the last valid config on transient parse errors. The extension dispatches side-effecting actions through `kontext://run?action=…&token=…&target=…` (plus optional `template=…`); the host accepts a command only when the token matches `ipc.token` in constant-time comparison, the action is known, targets are absolute paths without `..`, the URL stays within 256 KB, targets exist on disk and a New File destination is an existing directory. Never weaken these checks or write the token into logs, diagnostics or error text. Install the `GURL` Apple Event handler before claiming the single-instance lock, and keep the Settings UI in an `NSPopover` managed by `AppDelegate` (no SwiftUI `WindowGroup` that could intercept URL events).
- **Single instance.** Claim the session with a whole-file advisory `flock` lock keyed by the bundle identifier at `~/Library/Application Support/Kontext/<bundle-id>.instance.lock`, taken in `Sources/Kontext/main.swift` before any UI, delegate or network client exists. A secondary instance writes any captured `kontext://` URL to a private `0600` file under `~/Library/Application Support/Kontext/pending-urls/` (`0700`) and signals the primary with a payload-free `DistributedNotificationCenter` notification (never placing the token in `userInfo`), asks the primary to show Settings, and exits `0` without creating a status item. Never identify instances by process name and never terminate another process.
- **Version parity across both plists.** `CFBundleShortVersionString` and `CFBundleVersion` hold the same calendar version `YY.M.D.N` in `Sources/Kontext/Resources/Kontext-Info.plist` and in `Sources/KontextFinderSync/Resources/KontextFinderSync-Info.plist`; all four fields must match and strictly increase with every release. `scripts/release-metadata.sh` enforces this with `require_calendar_version`, `require_matching_extension_version` and `extract_release_notes`; `CHANGELOG.md` needs a non-empty `## <version> — <YYYY-MM-DD>` section dated with the version's Moscow date. A published version is immutable: never reuse, move or overwrite a released tag, release or artifact; correct it with a new version.
- **Updates.** Updating stays on Sparkle. `SUFeedURL` is HTTPS and resolves to the `appcast.xml` of the latest release; `SUPublicEDKey` stays in the host plist; the private EdDSA key stays in the login Keychain (`ed25519` item) only — never in the repository, artifacts, logs or shipped app. Keep `SUEnableAutomaticChecks = true`, `SUAutomaticallyUpdate = false` and a positive `SUScheduledCheckInterval` (86400). On launch the host re-registers the Finder extension (`lsregister -f`, `pluginkit -a`, `pluginkit -e use -i dev.gotacat.Kontext.FinderSync`) when the last registered version differs from the current one; `KONTEXT_SMOKE_SKIP_REGISTRATION=1` skips that registration and must stay supported for the smoke test and development copies.
- **Privacy.** No telemetry and no network traffic besides optional Sparkle update checks. File paths, file names, template contents and the IPC token must never reach logs, diagnostics, error strings or the update channel. Copy Path writes to the pasteboard only on an explicit user action.

## Releases

`.claude/skills/release` is the canonical release skill; `.agents/skills/release` is a repository-relative symlink to it, so Claude Code and Codex read one source. It is a private repository skill and must never be bundled into the application.

Publication is a separate, explicitly authorised step. The full procedure lives in `docs/RELEASING.md`; every release must attach `appcast.xml`, and the four version fields in both plists must be bumped together.

## Public repository

This repository is public. Keep maintainer-only material out of `README.md` and never commit local absolute paths. For consistency of the community files (`LICENSE`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `.github/`) with the owner's other public repositories, use an owner-designated reference. If none is documented, ask which repository to follow before changing policy.

## Validation

Run the baseline checks after code changes:

```sh
swift build
swift test
```

After changing release scripts or their regression tests:

```sh
python3 scripts/test-release-scripts.py
```

Verify calendar version, host/extension version parity and the changelog section (the release metadata script uses zsh):

```sh
zsh -c 'source scripts/release-metadata.sh; require_calendar_version; require_matching_extension_version; extract_release_notes >/dev/null'
```

After changing packaging, resources, application metadata or the extension:

```sh
scripts/package-app.sh
KONTEXT_SMOKE_STATIC_ONLY=1 scripts/smoke-test-app.sh dist/Kontext.app
scripts/smoke-test-app.sh dist/Kontext.app
```

The packaging script replaces the ignored `dist/Kontext.app` artifact and already runs the static smoke checks. `KONTEXT_SMOKE_STATIC_ONLY=1` checks plists, exact resource lists, private-file absence, `arm64`-only binaries, `_NSExtensionMain`, preserved extension entitlements and the code signature without launching anything. The full smoke test launches the packaged copy, so quit the installed Kontext first: only one instance may own a user session, and the script reports the bundle identity and session lock file that is in the way. The complete release gate is `scripts/release-checks.sh`.

There is no automated UI test suite; visually inspect affected Finder menu and Settings flows for UI changes, and confirm the live Finder right-click menu after installing a packaged copy.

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
- Multi-model work (Bake-off candidates, oracle panels, cross-model review) uses only Claude and GPT families unless the user asks otherwise.
- Unless the user explicitly authorizes a different shipping path, shipping for a delivery stage ends at local commits in the authorized checkout: do not push, open or update a pull request, merge, babysit, or write to a tracker. This is the project-defined shipping process for standalone `ce-work` and an explicit `commit only` override for interactive `ce-debug` runs within the stage. Publication after acceptance follows the user's explicit grant and repository instructions; without one, the owner publishes after acceptance.
- For any paid external action in a delivery stage, stay within the approved target, actions, attempt count, and budget; if a previous attempt's outcome is unknown, reconcile it through read-only status or receipts before considering another attempt rather than risking a duplicate paid action.
- Before planning, implementing, verifying, accepting, simplifying, reviewing, or retrying a paid action for a delivery stage with `ce-*` skills (`ce-plan`, `ce-work`, `ce-debug`, `ce-simplify-code`, `ce-code-review`), read `.agents/policies/compound-engineering.md` (and re-read it if compacted) — it owns stage Verification Contracts, depth assessment, per-unit fresh subagent commits, acceptance, simplify/review sequencing, and departures. If the file is missing or unreadable, stop only the dependent stage work and report it.
<!-- x9-context-files-generator:compound-engineering:end -->
