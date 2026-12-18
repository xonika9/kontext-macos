---
title: Kontext v1 Finder Context Menu - Plan
type: feat
date: 2026-12-17
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
---

# Kontext v1 Finder Context Menu - Plan

## Goal Capsule

- **Objective:** Give macOS Finder users a reliable, localized right-click context menu that copies the exact full path of any selected file, folder, or open directory and opens files or folders directly in Visual Studio Code without extra submenu clicks, with per-Mac customization and in-app updates.
- **Means:** Native macOS 26 SwiftPM application (`Kontext`) pairing a thin sandboxed `FIFinderSync` extension with a non-sandboxed menu-bar host app, SwiftUI settings, and a `rusifikator-macos`-aligned Sparkle release pipeline (KTD1, KTD2, KTD5).
- **Authority hierarchy:** Product Contract requirements (`R1`–`R13`) govern user-visible behavior; Planning Contract KTDs (`KTD1`–`KTD6`) govern implementation mechanisms within those constraints; Implementation Units (`U1`–`U6`) execute without overriding either.
- **Execution profile:** Single feature branch (`feat/kontext-v1`), local-only shipping merged locally into `main` on completion (user-directed override of PR/push).
- **Stop conditions:** Stop and report if ad-hoc `FinderSync` registration/IPC fails on macOS 27.2, if a session-settled decision proves infeasible, or if a blocking verification gate cannot pass.
- **Owner:** Autonomous `lfg` delivery run finishing with a local merge to `main`.

---

## Product Contract

### Summary

Kontext is a native macOS 26 menu-bar application and Finder Sync extension that replaces `MacNewFile` with a customizable, modular Finder context menu. In v1 it fixes `MacNewFile`'s truncated path-copy behavior so right-clicking a file or folder copies its full path including the item itself, adds a top-level "Open in VS Code" action, keeps "New File" available as an opt-in action, localizes all UI and Finder menu labels to the system language (Russian and English), and ships in a public repository matching `rusifikator-macos` with SwiftUI settings, calendar versioning (`YY.M.D.N`), and `Sparkle` auto-updates.

### Problem Frame

`MacNewFile` (3.1.0) only reads `targetedURL()` (the containing directory) and ignores `selectedItemURLs()`, so right-clicking a file or subfolder copies only its parent directory path. Its menu items are hardcoded in English, its actions rely on brittle `NSAppleScript` shell one-liners, and opening a folder in VS Code currently requires descending into macOS Quick Actions. Because Kontext will be used on two Macs (a developer workstation and a spouse's Mac) and extended incrementally over time, it needs per-machine toggleable actions, clean extensibility, system-language localization, and frictionless updates.

### Key Decisions

- **Application and repository identity: Kontext / `kontext-macos`.** (session-settled: user-directed — chosen over `Contexta`, `FinderPocket`, `FinderPlus`, `ClickCraft`: concise macOS-utility naming). Governs R12.
- **Public GitHub repository with Sparkle updates.** (session-settled: user-directed — chosen over self-hosted feed, split private/public repos, or manual updates: matches `rusifikator-macos` release workflow directly). Governs R11, R12.
- **Full SwiftUI Settings UI for per-Mac configuration.** (session-settled: user-directed — chosen over hand-edited JSON only: lets each Mac toggle developer vs everyday actions without rebuilding). Governs R7, R8.
- **Minimum deployment target macOS 26 (Apple Silicon `arm64`).** (session-settled: user-directed — chosen over supporting older macOS versions: both target Macs run current macOS matching `rusifikator-macos`). Governs R10.

### Requirements

**Core Finder actions**

- R1. Right-clicking one or more selected files or folders and choosing Copy Path copies the full POSIX path of each selected item (including the item's own name), separated by newlines when multiple items are selected.
- R2. Right-clicking empty background space inside a Finder folder and choosing Copy Path copies the full POSIX path of that open folder.
- R3. Right-clicking a file, folder, multiple items, or empty folder space and choosing Open in VS Code launches Visual Studio Code frontmost with those target URLs directly from the top-level context menu; the item is hidden when Visual Studio Code is not installed.
- R4. A New File submenu action creates a new file in the target folder (parent folder when right-clicking a file, the folder itself when right-clicking a folder or empty container) from built-in (`.txt`, `.md`) or user-provided templates without overwriting existing files (`Untitled.txt`, `Untitled 2.txt`, …), and selects the newly created file in Finder.
- R5. Default v1 enabled menu items are Copy Path (enabled), Open in VS Code (enabled), and New File (disabled by default, opt-in via Settings).

**Extensibility and configuration**

- R6. Finder menu actions are defined through a modular action registry so future actions (e.g., terminal launch, alternate `Option`-key actions, clipboard-to-file) can be added without rewriting extension plumbing.
- R7. A native SwiftUI Settings window lets the user enable/disable each action, reorder actions, open the custom templates folder, toggle Launch at Login, inspect and re-register the Finder extension, and check for updates.
- R8. Settings persist to a shared configuration file read by both the host application and the Finder Sync extension so menu changes take effect immediately without restarting the Mac.

**Localization and host behavior**

- R9. All Finder menu items, menu-bar items, and Settings controls localize automatically to the macOS system language with complete Russian (`ru`) and English (`en`) translations.
- R10. Kontext runs as a single-instance menu-bar-only application (`LSUIElement = true`) on macOS 26+ (`arm64`), refusing duplicate instances via an advisory file lock before creating UI.

**Updates and repository conventions**

- R11. In-app updates use `Sparkle` over HTTPS with EdDSA verification (`SUPublicEDKey`, `SUFeedURL`), calendar versioning (`YY.M.D.N`), and automatic `pluginkit` extension re-registration on version change.
- R12. Repository layout, build/package/smoke/release scripts, `CHANGELOG.md`, `README.md` / `README.en.md`, `docs/RELEASING.md`, `AGENTS.md`, community files, and local `release` skill mirror `rusifikator-macos` conventions.
- R13. Every packaged binary, framework, and extension is `arm64`-only, signed inner-to-outer (preserving `.appex` sandbox entitlements without `--deep` overwriting them) with valid `codesign --verify --deep --strict`, and free of private tooling, SwiftPM resource bundles, or secret material.

### Acceptance Examples

- AE1. Covers R1.
  - **Given:** Finder window open at `/Users/example/Documents/projects`, with folder `agent-skills` right-clicked (`selectedItemURLs = ["/Users/example/Documents/projects/agent-skills"]`, `targetedURL = "/Users/example/Documents/projects"`).
  - **When:** User triggers Copy Path.
  - **Then:** Clipboard contains `/Users/example/Documents/projects/agent-skills` (not `/Users/example/Documents/projects`).
- AE2. Covers R1.
  - **Given:** Finder window open at `/Users/example/Documents/projects/agent-skills`, with file `README.md` right-clicked.
  - **When:** User triggers Copy Path.
  - **Then:** Clipboard contains `/Users/example/Documents/projects/agent-skills/README.md`.
- AE3. Covers R2.
  - **Given:** Finder window open at `/Users/example/Documents/projects/agent-skills`, user right-clicks empty background space (`selectedItemURLs` empty, `targetedURL = "/Users/example/Documents/projects/agent-skills"`).
  - **When:** User triggers Copy Path.
  - **Then:** Clipboard contains `/Users/example/Documents/projects/agent-skills`.
- AE4. Covers R3.
  - **Given:** Visual Studio Code is installed at `/Applications/Visual Studio Code.app` and user right-clicks `agent-skills`.
  - **When:** User triggers Open in VS Code from the top-level context menu.
  - **Then:** Visual Studio Code becomes frontmost with `/Users/example/Documents/projects/agent-skills` opened.
- AE5. Covers R4, R5.
  - **Given:** User enables New File in Settings and triggers New File → Markdown inside a folder already containing `Untitled.md`.
  - **When:** Host creates the file.
  - **Then:** `Untitled 2.md` is created and revealed/selected in Finder, leaving `Untitled.md` untouched.

### Scope Boundaries

**Deferred to Follow-Up Work**

- Open in Terminal / configurable external editors list (Cursor, Zed, Ghostty, iTerm2).
- `Option`-key alternate menu items (copy filename, shell-escaped path, git-relative path).
- Create file from clipboard contents and Open on GitHub.
- Developer ID signing and notarization (upgrade path documented in `docs/RELEASING.md`, matching `rusifikator-macos`).

**Considered and Not Built**

- `NSAppleScript` / `do shell script` execution inside the Finder extension — rejected because it introduces shell-escaping bugs, Automation permission prompts, and monolithic `.appex` logic; non-sandboxed host execution via native Swift APIs eliminates all three. Revisit only if a future action requires scripting Finder internals with no `NSWorkspace` equivalent.
- Xcode project (`.xcodeproj`) build system — rejected because the live spike on macOS 27.2 confirmed SwiftPM builds a Mach-O `EXECUTE` `_NSExtensionMain` FinderSync binary directly and `scripts/package-app.sh` matches `rusifikator-macos`. Revisit only if SwiftPM drops `-e _NSExtensionMain` or asset-catalog compilation becomes mandatory.
- App Group shared container (`com.apple.security.application-groups`) — not used in v1 because ad-hoc signed builds without a Team ID can hit container-resolution or TCC issues on macOS 15+; real-home `temporary-exception.files.home-relative-path.read-only` works reliably for ad-hoc distribution. Revisit if moving to Developer ID + App Sandbox on the host app.
- Payload temp-file IPC for >256 KB multi-selections — not built in v1 because `Copy Path` executes directly in `.appex` without URL IPC, `New File` passes one directory URL, and 256 KB covers ~2,000 file paths for `Open in VS Code`; oversized URLs are rejected cleanly. Revisit if a bulk file-processing action requires thousands of paths.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **Thin sandboxed `FIFinderSync` extension + non-sandboxed host app.** The `.appex` runs sandboxed (mandatory for `com.apple.FinderSync`) and stays minimal: it resolves targets via `SelectionResolver` (re-reading `selectedItemURLs()` and `targetedURL()` fresh in action handlers), reads config, builds localized `NSMenu` using only XPC-preserved properties (`title`, `image`, `tag`, `@objc` selector `action`, `submenu` — never `representedObject` or closures), executes `Copy Path` directly into `NSPasteboard.general`, and forwards side-effecting actions (`Open in VS Code`, `New File`) to the non-sandboxed host app. Sidebar context menus (`.contextualMenuForSidebar`) return `nil`. (Governs R1–R6, R8, R10).
- KTD2. **Pure SwiftPM multi-target package + non-`--deep` inner-to-outer signing in `scripts/package-app.sh`.** `Package.swift` defines `KontextCore` (library compiled with `-application-extension`), `Kontext` (executable linking `Sparkle` with `@executable_path/../Frameworks` rpath), and `KontextFinderSync` (executable compiled with `-application-extension`, linked with `-Xlinker -e -Xlinker _NSExtensionMain` against `FinderSync` and `AppKit`, no Sparkle rpath). Neither target declares SwiftPM `resources:` (all `.lproj`, plists, `.entitlements`, and `.icns` are in `exclude:` and copied explicitly by `scripts/package-app.sh`), avoiding fatal `Bundle.module` lookups. Signing **never** uses `--deep`: it signs `Sparkle.framework` inner binaries and framework, then `KontextFinderSync.appex` with `--entitlements`, then `Kontext.app` without `--deep`. (Governs R10, R12, R13).
- KTD3. **Shared JSON configuration and IPC token at real user home `~/Library/Application Support/Kontext/`.** Inside a sandboxed `.appex`, `FileManager.default.homeDirectoryForCurrentUser` resolves to the sandbox container; `KontextCore` resolves the real user home via `getpwuid(getuid())` so both the non-sandboxed host (read-write) and the sandboxed `.appex` (granted `com.apple.security.temporary-exception.files.home-relative-path.read-only` for `/Library/Application Support/Kontext/`) access `config.json`, `ipc.token`, and `Templates/`. Host writes `config.json` atomically (`temp` + rename in place) and then posts a concrete-named `DistributedNotificationCenter` notification (no `userInfo`). Extension caches the last valid config keyed on `(mtime, size, inode)` and retains it on transient parse error rather than falling back to defaults mid-write. (Governs R7, R8).
- KTD4. **Authenticated custom URL scheme (`kontext://run`) with cold-start and secondary-instance forwarding.** Host generates a 32-byte random hex `ipc.token` (`0o600`) in `~/Library/Application Support/Kontext/ipc.token`. Extension encodes `kontext://run?action=<id>&token=<token>&target=<encoded-path>...` (enforcing a 256 KB URL ceiling) and dispatches it via `NSWorkspace.shared.open(_:configuration:)`. Host validates the token in constant time, verifies absolute standardized existing paths (rejecting `..` traversal and ensuring `createFile` targets an existing directory), and launches VS Code frontmost via `/usr/bin/open -b com.microsoft.VSCode <paths...>` (fallback to `NSWorkspace` with `activates = true`). In `main.swift`, an `NSAppleEventManager` `GURL` handler captures cold-start URLs before `SingleInstanceGate`: the primary instance queues them until `AppDelegate` is ready, while a secondary instance briefly drains the run loop (~0.4s) to forward any received URL to the primary via `DistributedNotificationCenter` before exiting. Settings UI is hosted in an `NSWindow` managed by `AppDelegate` (no SwiftUI `WindowGroup` that could intercept URL events). (Governs R3, R4, R6, R10).
- KTD5. **Mirrored `rusifikator-macos` operational scaffolding with dual-plist versioning.** Single-instance advisory `flock` lock in `main.swift`, `LoginItemController` with `SMAppService.mainApp` + `/Applications` `LaunchAgent` fallback, `SparkleUpdaterService` with EdDSA public key and `YY.M.D.N` calendar versions synchronized across both `Kontext-Info.plist` and `KontextFinderSync-Info.plist`, and full `scripts/*` verification gates. On launch, `FinderExtensionManager` skips automatic registration when `KONTEXT_SMOKE_SKIP_REGISTRATION=1`, otherwise compares `CFBundleVersion` against the last registered version and runs `lsregister -f` + `pluginkit -a` + `pluginkit -e use`. (Governs R10, R11, R12, R13).
- KTD6. **Explicit `.lproj` localization bundles without `Bundle.module`.** Both `Kontext.app/Contents/Resources/{ru,en}.lproj/Localizable.strings` and `KontextFinderSync.appex/Contents/Resources/{ru,en}.lproj/Localizable.strings` ship complete translations with `CFBundleLocalizations = ["ru", "en"]`. `KontextLocalization` always takes an explicit `Bundle` (`Bundle.main` in host, `Bundle(for: KontextFinderSync.self)` in `.appex`). Unit tests assert key parity across both bundles and both languages. (Governs R9).

### High-Level Technical Design

```mermaid
flowchart TB
  Finder["macOS Finder"] --> Ext["KontextFinderSync.appex (Sandboxed)"]
  Ext -->|reads config.json, ipc.token, Templates/| SupportDir["~/Library/Application Support/Kontext/"]
  Ext -->|Copy Path: direct| Pasteboard["NSPasteboard.general"]
  Ext -->|Open in VS Code / New File: kontext://run + token| Host["Kontext.app (Menu Bar, Non-Sandboxed)"]
  Host -->|atomic write + distributed notify| SupportDir
  Host -->|ActionExecutor| Target["VS Code (/usr/bin/open -b) / FileManager"]
  Host -->|Sparkle 2| Releases["GitHub Releases appcast.xml + DMG"]
  Host -->|lsregister + pluginkit| Finder
```

```mermaid
sequenceDiagram
  participant U as User in Finder
  participant E as KontextFinderSync.appex
  participant H as Kontext.app (Host)
  participant A as VS Code / Filesystem

  U->>E: Right-click item(s) or empty folder
  E->>E: Load cached config (mtime/size/inode) & template snapshot
  E->>U: Localized NSMenu (title, icon, tag, @objc action)
  alt Copy Path
    U->>E: Click Copy Path
    E->>E: Re-read selectedItemURLs / targetedURL -> NSPasteboard
  else Open in VS Code / New File
    U->>E: Click action (template resolved via tag)
    E->>E: Re-read selectedItemURLs / targetedURL + ipc.token
    E->>H: NSWorkspace.open(kontext://run?action=...&token=...&target=...)
    H->>H: Validate token & paths via ActionURLCodec
    H->>A: Open VS Code frontmost OR create file & select in Finder
  end
```

### Output Structure

```text
kontext-macos/
├── Package.swift
├── AGENTS.md
├── CLAUDE.md
├── CHANGELOG.md
├── CODE_OF_CONDUCT.md
├── CONTRIBUTING.md
├── LICENSE
├── README.md
├── README.en.md
├── SECURITY.md
├── .gitignore
├── .github/
│   ├── PULL_REQUEST_TEMPLATE.md
│   └── ISSUE_TEMPLATE/
├── .claude/skills/release/SKILL.md
├── .agents/
│   ├── policies/compound-engineering.md
│   └── skills/release -> ../../.claude/skills/release
├── docs/
│   ├── RELEASING.md
│   └── plans/
├── Sources/
│   ├── KontextCore/
│   │   ├── ActionURLCodec.swift
│   │   ├── FileTemplateCatalog.swift
│   │   ├── IPCTokenStore.swift
│   │   ├── KontextAction.swift
│   │   ├── KontextConfig.swift
│   │   ├── KontextConstants.swift
│   │   ├── KontextLocalization.swift
│   │   └── SelectionResolver.swift
│   ├── Kontext/
│   │   ├── main.swift
│   │   ├── App/
│   │   ├── Actions/
│   │   ├── Settings/
│   │   ├── System/
│   │   ├── Updates/
│   │   └── Resources/
│   └── KontextFinderSync/
│       ├── FinderSync.swift
│       └── Resources/
├── Tests/KontextTests/
└── scripts/
    ├── package-app.sh
    ├── smoke-test-app.sh
    ├── make-dmg.sh
    ├── build-release-artifacts.sh
    ├── verify-release-artifacts.sh
    ├── release-metadata.sh
    ├── release-checks.sh
    ├── next-version.sh
    └── test-release-scripts.py
```

### Assumptions

- The Sparkle EdDSA key pair already stored in the owner's login Keychain (`SUPublicEDKey = XGBZh5qN2Gim5ICm5QTM/pUDYVoo6JTLANn27aCdxLk=`, matching `rusifikator-macos`) is reused so `generate_appcast` and `sign_update` work without creating conflicting default Keychain entries.
- GitHub repository URL for future releases and Sparkle feed will be `https://github.com/xonika9/kontext-macos`.
- No remote push or GitHub repository creation happens in this run; work ends committed and merged locally onto `main`.

### Risks and Dependencies

- **macOS 27.2 sandbox `temporary-exception` read inside `.appex`:** The live spike confirmed SwiftPM `_NSExtensionMain` build, ad-hoc signing, `lsregister` + `pluginkit` registration, and Finder spawning with `-AppleLanguages ("ru-RU")`. End-to-end `kontext://run` dispatch to the packaged host app is verified automatically in `scripts/smoke-test-app.sh`; interactive Finder right-click menu rendering and live `.appex` config reload inside Finder are documented as a manual check (cannot be headlessly automated without UI scripting Finder).
- **Hidden directory exclusion by PlugInKit:** Confirmed in the spike that LaunchServices/PlugInKit ignores bundles inside dot-prefixed directories; packaging to `dist/Kontext.app` inside `~/Documents/projects/kontext-macos` avoids this.
- **Visual Studio Code detection:** Look up via bundle identifier `com.microsoft.VSCode` first (`NSWorkspace.urlForApplication(withBundleIdentifier:)`), falling back to `/Applications/Visual Studio Code.app`.

---

## Implementation Units

### U1. Package manifest and KontextCore shared domain library

- **Goal:** Establish `Package.swift` and the shared `KontextCore` module containing action registry, config persistence, IPC token store, Finder target resolution, URL IPC codec, file template catalog, and explicit-bundle localization helpers.
- **Requirements:** R1, R2, R4, R5, R6, R8, R9, R10.
- **Dependencies:** None.
- **Files:**
  - Create `Package.swift`
  - Create `Sources/KontextCore/KontextConstants.swift`
  - Create `Sources/KontextCore/KontextAction.swift`
  - Create `Sources/KontextCore/KontextConfig.swift`
  - Create `Sources/KontextCore/IPCTokenStore.swift`
  - Create `Sources/KontextCore/SelectionResolver.swift`
  - Create `Sources/KontextCore/ActionURLCodec.swift`
  - Create `Sources/KontextCore/FileTemplateCatalog.swift`
  - Create `Sources/KontextCore/KontextLocalization.swift`
  - Create `Tests/KontextTests/SelectionResolverTests.swift`
  - Create `Tests/KontextTests/ActionURLCodecTests.swift`
  - Create `Tests/KontextTests/KontextConfigTests.swift`
  - Create `Tests/KontextTests/FileTemplateCatalogTests.swift`
- **Approach:**
  1. Configure `Package.swift` per KTD2 (Swift 6.2+, `.macOS(.v26)`, `Sparkle` from `2.9.4`, `-application-extension` on both `KontextCore` and `KontextFinderSync`, Sparkle rpath only on `Kontext`, `exclude:` for all non-Swift resource directories so SwiftPM never generates `Bundle.module` or unhandled-file warnings).
  2. Implement `SelectionResolver` per KTD1 and R1/R2/R4: handle `.items` (prefer non-empty `selectedItemURLs`), `.container` (use `targetedURL`), `.toolbar` (use `targetedURL`), and `.sidebar` (return empty / hidden); format newline-joined POSIX paths; resolve creation directory cleanly for files vs directories.
  3. Implement `KontextAction` registry, `KontextConfig` atomic store with `(mtime, size, inode)` cache validation and last-valid-config retention per KTD3, and `IPCTokenStore` (`0o600` 32-byte hex token + constant-time comparison) per KTD4.
  4. Implement `ActionURLCodec` per KTD4: encode/decode `kontext://run` with required token, action ID, optional template ID, and validated absolute paths (rejecting wrong scheme, missing/invalid token, unknown actions, `..` traversal, >256 KB URLs).
  5. Implement `FileTemplateCatalog` (built-in `.txt`/`.md`, user `Templates/` scanner ignoring dotfiles/directories, collision-safe filename allocation) and `KontextLocalization` per KTD6 (always taking explicit `Bundle`).
- **Patterns to follow:** `rusifikator-macos/Package.swift` for Swift 6 settings and Sparkle dependency declaration.
- **Test scenarios:**
  - `SelectionResolverTests` (catches target-resolution and path-formatting bugs across all Finder menu kinds; misses real Finder XPC):
    - Covers AE1: right-click folder in parent directory returns clicked folder path, not parent.
    - Covers AE2: right-click file in folder returns full file path including filename.
    - Covers AE3: right-click empty container space with empty selection returns container folder path.
    - Multi-selection of files and folders returns all paths joined by `\n` in order.
    - Sidebar menu kind returns empty result; toolbar menu kind uses `targetedURL`; nil/empty inputs return empty result safely.
    - Creation directory resolution returns parent directory for a clicked file, the folder itself for a clicked folder, and container for empty space.
  - `ActionURLCodecTests`:
    - Round-trip encoding/decoding for `openInVSCode` with paths containing spaces, Cyrillic characters, quotes, and multiple targets (including N=1000 paths within limit).
    - Round-trip for `createFile` with built-in and custom template identifiers.
    - Rejects wrong URL scheme, missing/wrong IPC token, unknown action ID, missing targets, relative/`..` traversal paths, and URLs exceeding 256 KB.
  - `KontextConfigTests`:
    - Default config has `copyPath` enabled, `openInVSCode` enabled, `createFile` disabled in canonical order.
    - Round-trip atomic save/load preserves action order and toggles; unknown future action IDs are ignored gracefully; corrupt JSON preserves cached last-valid config when cached, or falls back to defaults on cold read.
    - `IPCTokenStore` creates a `0o600` token on demand, reuses existing valid token, and validates constant-time equality.
  - `FileTemplateCatalogTests`:
    - Covers AE5: `Untitled.md` existing yields `Untitled 2.md`, then `Untitled 3.md`.
    - Discovers custom templates in a temporary directory while ignoring hidden dotfiles and subdirectories.
- **Verification:** `swift build --target KontextCore` and `swift test` pass with zero warnings and all `KontextCore` scenarios green.

### U2. Host action execution, system controllers, and Sparkle update layer

- **Goal:** Implement host-side action execution (`ActionExecutor`, `VSCodeLocator`), single-instance lock with secondary URL forwarding, login-item management, Finder extension registration manager, app metadata, and `Sparkle` updater service.
- **Requirements:** R1, R2, R3, R4, R7, R10, R11.
- **Dependencies:** U1.
- **Files:**
  - Create `Sources/Kontext/Actions/VSCodeLocator.swift`
  - Create `Sources/Kontext/Actions/ActionExecutor.swift`
  - Create `Sources/Kontext/App/AppMetadata.swift`
  - Create `Sources/Kontext/System/SingleInstance.swift`
  - Create `Sources/Kontext/System/LoginItemController.swift`
  - Create `Sources/Kontext/System/FinderExtensionManager.swift`
  - Create `Sources/Kontext/Updates/UpdateState.swift`
  - Create `Sources/Kontext/Updates/UpdateErrorMapping.swift`
  - Create `Sources/Kontext/Updates/SparkleUpdaterService.swift`
  - Create `Sources/Kontext/Updates/UpdateViewModel.swift`
  - Create `Tests/KontextTests/ActionExecutorTests.swift`
  - Create `Tests/KontextTests/SingleInstanceTests.swift`
  - Create `Tests/KontextTests/FinderExtensionManagerTests.swift`
  - Create `Tests/KontextTests/AppMetadataAndUpdateTests.swift`
- **Approach:**
  1. Implement `VSCodeLocator` (protocol-backed for tests) resolving `com.microsoft.VSCode` via `NSWorkspace` with `/Applications/Visual Studio Code.app` fallback.
  2. Implement `ActionExecutor` (injecting app launcher, pasteboard writer, file manager, and template catalog) per KTD4: validate that targets exist on disk (and `createFile` destination is a directory), launch VS Code frontmost via `/usr/bin/open -b com.microsoft.VSCode <paths...>` (fallback `NSWorkspace` with `activates = true`), create template files and reveal/select in Finder, and expose `copyPath` as an explicit host fallback delegating path formatting to `KontextCore`.
  3. Port `SingleInstance.swift`, `LoginItemController.swift`, `AppMetadata.swift`, and `Updates/*` from `rusifikator-macos`, adapted to `dev.gotacat.Kontext`, `Kontext` support paths, RU/EN localization, and distributed URL-forwarding channel for secondary instances (KTD4).
  4. Implement `FinderExtensionManager` (with injectable command runner) per KTD5: parse `pluginkit -m -v -i dev.gotacat.Kontext.FinderSync`, run `lsregister -f` + `pluginkit -a` + `pluginkit -e use`, respect `KONTEXT_SMOKE_SKIP_REGISTRATION=1`, track last-registered `CFBundleVersion` in `UserDefaults`, and open System Settings Login Items & Extensions.
- **Patterns to follow:** `rusifikator-macos/Sources/Rusifikator/System/SingleInstance.swift`, `LoginItemController.swift`, and `Updates/SparkleUpdaterService.swift`.
- **Test scenarios:**
  - `ActionExecutorTests` (catches command execution, path validation, and file creation regressions without launching external GUI apps):
    - Covers AE4: `openInVSCode` invokes frontmost launcher with VS Code bundle identifier and all existing target URLs.
    - `openInVSCode` returns structured unavailable error when VS Code is absent or targets do not exist.
    - Covers AE5: `createFile` creates `Untitled.md`, then `Untitled 2.md` on collision, copies content from a custom template file, rejects non-directory/missing destinations, and calls reveal/select with the created file URL.
  - `SingleInstanceTests`:
    - Primary instance claims lock and receives activation and forwarded-URL notifications; secondary instance fails lock, forwards a pending URL or activation request, and returns `.secondary`.
  - `FinderExtensionManagerTests`:
    - Parses `pluginkit` output for `+` (enabled), `-` (disabled), and empty/missing (not registered).
    - Auto-registration runs when stored version differs from current `CFBundleVersion`, skips when unchanged, and skips when `KONTEXT_SMOKE_SKIP_REGISTRATION=1`.
  - `AppMetadataAndUpdateTests`:
    - Calendar version formatting and `UpdateViewModel` state transitions on found update / no update / error.
- **Verification:** `swift test` passes all new and existing unit tests cleanly.

### U3. Finder Sync Extension (`KontextFinderSync`)

- **Goal:** Build the sandboxed `FIFinderSync` extension that renders localized dynamic menus from shared config, copies full paths directly, and dispatches authenticated actions to the host app.
- **Requirements:** R1, R2, R3, R4, R5, R6, R8, R9.
- **Dependencies:** U1.
- **Files:**
  - Create `Sources/KontextFinderSync/FinderSync.swift`
  - Create `Sources/KontextFinderSync/Resources/KontextFinderSync-Info.plist`
  - Create `Sources/KontextFinderSync/Resources/KontextFinderSync.entitlements`
  - Create `Sources/KontextFinderSync/Resources/ru.lproj/Localizable.strings`
  - Create `Sources/KontextFinderSync/Resources/en.lproj/Localizable.strings`
- **Approach:**
  1. Implement `@objc(KontextFinderSync) final class KontextFinderSync: FIFinderSync` per KTD1/KTD3/KTD4/KTD6: observe `/` (`directoryURLs`), subscribe to the concrete-named `DistributedNotificationCenter` config-change notification, and reload cached config via `(mtime, size, inode)` in `menu(for:)`.
  2. In `menu(for:)`: return `nil` for `.contextualMenuForSidebar`; snapshot `FileTemplateCatalog` templates; build `NSMenu` using only XPC-safe fields (`title` localized via `Bundle(for: KontextFinderSync.self)`, SF Symbol `image`, `tag` = template index, dedicated `@objc` `action` selectors `copyPathAction(_:)`, `openInVSCodeAction(_:)`, `createFileAction(_:)`, and `submenu`). Hide `Open in VS Code` when `NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode")` and `/Applications/Visual Studio Code.app` are absent.
  3. In each `@objc` handler: re-read `FIFinderSyncController.default().selectedItemURLs()` and `targetedURL()` fresh, resolve via `SelectionResolver`:
     - `copyPathAction`: write formatted full path(s) directly to `NSPasteboard.general`.
     - `openInVSCodeAction` / `createFileAction`: read `ipc.token`, encode `kontext://run` via `ActionURLCodec`, and open via `NSWorkspace.shared.open(_:configuration:)`.
  4. Populate `KontextFinderSync-Info.plist` (`CFBundlePackageType = XPC!`, `CFBundleDevelopmentRegion = ru`, `CFBundleLocalizations = ["ru", "en"]`, `CFBundleShortVersionString = 26.12.17.1`, `CFBundleVersion = 26.12.17.1`, `LSMinimumSystemVersion = 26.0`, `NSExtension` pointing to `com.apple.FinderSync` / `KontextFinderSync`) and `KontextFinderSync.entitlements` (`app-sandbox = true` + `temporary-exception.files.home-relative-path.read-only = ["/Library/Application Support/Kontext/"]`).
- **Patterns to follow:** Live spike validated on macOS 27.2 (`_NSExtensionMain` + `app-sandbox` + `temporary-exception`).
- **Test scenarios:**
  - Domain logic (`SelectionResolver`, `ActionURLCodec`, `FileTemplateCatalog`) is covered in `U1`, localization parity in `U4`, and Mach-O `_NSExtensionMain`, entitlements preservation, `codesign`, and `pluginkit` registration in `U5` smoke tests.
- **Verification:** `swift build -c release --target KontextFinderSync` succeeds cleanly with `_NSExtensionMain` symbol and zero compiler warnings.

### U4. Menu-bar host app, SwiftUI Settings UI, localization, and icon

- **Goal:** Build the menu-bar host application entry point, cold-start/forwarded URL handler, SwiftUI Settings window, RU/EN localization resources, and macOS app icon.
- **Requirements:** R3, R4, R5, R7, R8, R9, R10, R11.
- **Dependencies:** U1, U2, U3.
- **Files:**
  - Create `Sources/Kontext/main.swift`
  - Create `Sources/Kontext/App/KontextApp.swift`
  - Create `Sources/Kontext/App/AppDelegate.swift`
  - Create `Sources/Kontext/Settings/SettingsViewModel.swift`
  - Create `Sources/Kontext/Settings/SettingsView.swift`
  - Create `Sources/Kontext/Resources/Kontext-Info.plist`
  - Create `Sources/Kontext/Resources/Kontext.icns`
  - Create `Sources/Kontext/Resources/ru.lproj/Localizable.strings`
  - Create `Sources/Kontext/Resources/en.lproj/Localizable.strings`
  - Create `Tests/KontextTests/SettingsViewModelTests.swift`
  - Create `Tests/KontextTests/LocalizationParityTests.swift`
- **Approach:**
  1. Wire `main.swift` per KTD4/KTD5: install an `NSAppleEventManager` `GURL` interceptor before claiming `SingleInstanceGate.shared`; on `.primary` buffer any early URL for `AppDelegate`; on `.secondary` run the run loop briefly (~0.4s) to forward any `kontext://` URL to the primary via `DistributedNotificationCenter` and exit `0`.
  2. Implement `AppDelegate` (no SwiftUI `WindowGroup`): ensure `ipc.token` and `Templates/` exist, create `NSStatusItem` menu (Settings, Finder extension status + Reload, Check for Updates, Version header, Quit), handle both `application(_:open urls:)` and forwarded-URL notifications via `ActionURLCodec` → `ActionExecutor`, run `FinderExtensionManager.ensureRegisteredIfNeeded()` on launch, and host `SettingsView` inside a managed `NSWindow`.
  3. Implement `SettingsViewModel` and native macOS 26 SwiftUI `SettingsView` (grouped `Form`): toggle and reorder menu actions, show VS Code detection status, open `Templates/` folder, show live Finder extension status + "Enable / Reload" + "Open System Settings", toggle Launch at Login, and drive `Sparkle` update checks. Every config save writes atomically and broadcasts the distributed reload notification.
  4. Generate a multi-resolution `Kontext.icns` via CoreGraphics + `iconutil` and author complete `ru.lproj` and `en.lproj` strings for Host and Extension. Set `CFBundleURLTypes` (`kontext`), `CFBundleLocalizations` (`ru`, `en`), `SUFeedURL`, `SUPublicEDKey`, and calendar version `26.12.17.1` in `Kontext-Info.plist`.
- **Patterns to follow:** `rusifikator-macos/Sources/Rusifikator/main.swift`, `App/AppDelegate.swift`, `Settings/SettingsView.swift`.
- **Test scenarios:**
  - `SettingsViewModelTests`:
    - Toggling an action persists updated config atomically and triggers reload notification.
    - Reordering actions updates persisted order while preserving enabled flags.
    - Refreshing extension status updates view model state cleanly.
  - `LocalizationParityTests`:
    - Host `ru.lproj` and `en.lproj` contain identical non-empty key sets.
    - Extension `ru.lproj` and `en.lproj` contain identical non-empty key sets covering every `KontextAction` localization key.
- **Verification:** `swift build` and `swift test` pass with zero warnings.

### U5. Packaging, smoke tests, and release automation scripts

- **Goal:** Create the `rusifikator-macos`-style packaging, smoke-test, DMG, appcast, and release verification scripts adapted for a host app + sandboxed `FinderSync` `.appex`.
- **Requirements:** R11, R12, R13.
- **Dependencies:** U3, U4.
- **Files:**
  - Create `scripts/release-metadata.sh`
  - Create `scripts/next-version.sh`
  - Create `scripts/package-app.sh`
  - Create `scripts/smoke-test-app.sh`
  - Create `scripts/make-dmg.sh`
  - Create `scripts/build-release-artifacts.sh`
  - Create `scripts/verify-release-artifacts.sh`
  - Create `scripts/release-checks.sh`
  - Create `scripts/test-release-scripts.py`
- **Approach:**
  1. Implement `package-app.sh` per KTD2: build `Kontext` and `KontextFinderSync` in release mode, assemble `dist/Kontext.app` and `Contents/PlugIns/KontextFinderSync.appex`, thin `Sparkle.framework` to `arm64`, strip Sparkle headers and local symbols, copy explicit `.lproj` bundles, `Kontext.icns`, and Info.plists, then sign strictly **without `--deep`**: `Sparkle.framework` inner binaries/XPCs → `Sparkle.framework` → `KontextFinderSync.appex` with `--entitlements` → `Kontext.app` without `--deep`, followed by `codesign --verify --deep --strict`.
  2. Implement `smoke-test-app.sh` per KTD2/KTD4/KTD5:
     - Static checks: `plutil -lint` on both Info.plists, version equality between host and appex, `CFBundleURLTypes` (`kontext`), Sparkle HTTPS feed & 32-byte `SUPublicEDKey`, exact expected resource lists for host (`Kontext.icns`, `ru.lproj`, `en.lproj`) and appex (`ru.lproj`, `en.lproj`), zero `*.bundle` SwiftPM artifacts or private files, `arm64`-only Mach-O binaries, `_NSExtensionMain` in appex, `codesign -d --entitlements :-` verifying `com.apple.security.app-sandbox=true` and `/Library/Application Support/Kontext/` on `.appex`, and strict deep codesign verify.
     - Live checks (with `KONTEXT_SMOKE_SKIP_REGISTRATION=1` so installed `/Applications/Kontext.app` is untouched): launch primary instance, verify single-instance lock and secondary exit, run live `kontext://run?action=createFile&target=<tmpdir>&template=md&token=<token>` twice and assert `Untitled.md` + `Untitled 2.md` are created, run an invalid-token `kontext://run` and assert no file is created, and test `pluginkit -a` registration + cleanup on `.appex`.
  3. Port `release-metadata.sh` (checking both host and appex plists), `next-version.sh`, `make-dmg.sh`, `build-release-artifacts.sh`, `verify-release-artifacts.sh`, `release-checks.sh`, and `test-release-scripts.py`.
- **Execution note:** Verify directly by running `scripts/package-app.sh`, `scripts/smoke-test-app.sh dist/Kontext.app`, `scripts/make-dmg.sh`, and `python3 scripts/test-release-scripts.py`.
- **Patterns to follow:** `rusifikator-macos/scripts/*`, replacing `--deep` signing and `Rusifikator`-specific resource/prompt assertions.
- **Test scenarios:**
  - `test-release-scripts.py`: validates calendar version parsing, host/appex version parity checks, changelog note extraction, duplicate/missing version rejection, and release verification guards in isolated temp directories.
  - `smoke-test-app.sh dist/Kontext.app`: validates static invariants, preserved `.appex` entitlements, live primary/secondary single-instance behavior, live authenticated `kontext://run` file creation + collision + bad-token rejection, and `pluginkit` registration/cleanup.
- **Verification:** `scripts/package-app.sh`, `scripts/smoke-test-app.sh dist/Kontext.app`, `scripts/make-dmg.sh`, and `python3 scripts/test-release-scripts.py` exit 0 cleanly.

### U6. Public repository documentation, community files, and release skill

- **Goal:** Complete the public repository structure mirroring `rusifikator-macos` with bilingual READMEs, changelog, release guide, agent instructions, community health files, and local release skill.
- **Requirements:** R11, R12.
- **Dependencies:** U5.
- **Files:**
  - Create `.gitignore`
  - Create `LICENSE`
  - Create `README.md`
  - Create `README.en.md`
  - Create `CHANGELOG.md`
  - Create `CONTRIBUTING.md`
  - Create `SECURITY.md`
  - Create `CODE_OF_CONDUCT.md`
  - Create `AGENTS.md`
  - Create `CLAUDE.md`
  - Create `docs/RELEASING.md`
  - Create `.github/PULL_REQUEST_TEMPLATE.md`
  - Create `.github/ISSUE_TEMPLATE/bug_report.yml`
  - Create `.github/ISSUE_TEMPLATE/feature_request.yml`
  - Create `.github/ISSUE_TEMPLATE/config.yml`
  - Create `.claude/skills/release/SKILL.md`
  - Create `.agents/skills/release` (symlink to `../../.claude/skills/release`)
  - Create `.agents/policies/compound-engineering.md`
- **Approach:**
  1. Author `README.md` (Russian) and `README.en.md` (English) documenting features, installation (including ad-hoc Gatekeeper unblock and enabling the Finder extension on macOS 26+), Settings usage, custom templates, and updates without exposing local paths or maintainer internals.
  2. Author `CHANGELOG.md` with initial `## 26.12.17.1 — 2026-12-17` section matching both plists.
  3. Port `docs/RELEASING.md` (documenting dual-plist version bumps and `lsregister -u` cleanup of duplicate dev copies), `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `LICENSE`, `.github/*`, `AGENTS.md`, `CLAUDE.md`, `.agents/policies/compound-engineering.md`, and `.claude/skills/release/SKILL.md` adapted cleanly for `Kontext` (`xonika9/kontext-macos`).
- **Patterns to follow:** `rusifikator-macos` root docs, `.github/`, `docs/RELEASING.md`, and `.claude/skills/release/`.
- **Test scenarios:**
  - `Test expectation: none -- documentation, community metadata, and repository templates; validated via scripts/smoke-test-app.sh (ensuring no private files leak into the bundle) and scripts/test-release-scripts.py (changelog and metadata format).`
- **Verification:** `scripts/package-app.sh`, `scripts/smoke-test-app.sh dist/Kontext.app`, `scripts/make-dmg.sh`, and secret/version/changelog checks pass cleanly.

---

## Verification Contract

| Gate | Command | Scope | Blocking |
|---|---|---|---|
| Build | `swift build` | All SwiftPM targets (`KontextCore`, `Kontext`, `KontextFinderSync`) with zero warnings | blocking |
| Unit tests | `swift test` | `KontextTests` (`SelectionResolver`, `ActionURLCodec`, `KontextConfig`, `FileTemplateCatalog`, `ActionExecutor`, `SingleInstance`, `FinderExtensionManager`, `SettingsViewModel`, `LocalizationParity`, `AppMetadata`, `Updates`) | blocking |
| Release script tests | `python3 scripts/test-release-scripts.py` | Release guard regression suite including dual-plist parity | blocking |
| Bundle packaging | `scripts/package-app.sh` | Release build, `.app` + `.appex` assembly, arm64 thinning, inner-to-outer signing without `--deep` | blocking |
| Bundle & live smoke | `scripts/smoke-test-app.sh dist/Kontext.app` | Static invariants, `.appex` sandbox entitlements, `_NSExtensionMain`, live single-instance lock, live authenticated `kontext://run` createFile + bad-token rejection, `pluginkit` registration/cleanup | blocking |
| DMG build | `scripts/make-dmg.sh` | ULMO DMG assembly and `hdiutil verify` | blocking |
| Secret & version gate | Secret scan + `require_calendar_version` + dual-plist parity + `extract_release_notes` | Clean tree secret check, `YY.M.D.N` parity across host & appex, `CHANGELOG.md` section | blocking |

**Not automated (manual verification checklist after install to `/Applications/Kontext.app`):**
- Right-clicking a folder/file/empty space in Finder UI to confirm live localized menu rendering (`Скопировать путь`, `Открыть в VS Code`) and live config toggle reload from Settings.
- Interactive Keychain-backed `generate_appcast` / `verify-release-artifacts.sh` (requires macOS Keychain GUI authorization for `ed25519` private key on first run).

---

## Definition of Done

- Every requirement (`R1`–`R13`) and acceptance example (`AE1`–`AE5`) is implemented and traced to passing tests or smoke checks.
- Every unit (`U1`–`U6`) is committed atomically on `feat/kontext-v1` with passing unit verification before moving to the next.
- All blocking checks in the Verification Contract pass on a clean working tree.
- Code simplification (`ce-simplify-code`) and code review (`ce-code-review`) have completed, with accepted fixes committed and verified.
- No temporary spike files, debug artifacts, or abandoned-attempt code remain in the repository or system `pluginkit` registry.
- `feat/kontext-v1` is cleanly merged locally into `main` (no remote push or PR, per user instruction).
