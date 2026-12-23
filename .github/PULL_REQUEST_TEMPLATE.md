## What changes

<!-- One or two sentences on the behavior that changes, from the user's side. -->

## Why

<!-- The problem this solves. Link an issue if there is one. -->

## How it was verified

<!-- Name what you actually ran and what it said. An honest gap is fine. -->

- [ ] `swift build`
- [ ] `swift test`
- [ ] `python3 scripts/test-release-scripts.py` (if release scripts or guards changed)
- [ ] `scripts/package-app.sh` and `scripts/smoke-test-app.sh` (if packaging, resources or metadata changed)
- [ ] Affected Finder menu and Settings flows inspected visually (if the interface changed)

## Data safety

- [ ] No personal file paths, file names, template contents or IPC tokens are included in this pull request, commits, logs or attachments.
- [ ] Any test or reproduction data is synthetic.

## Contracts

- [ ] Copy Path still copies the full path of every selected item, or the open folder for empty background.
- [ ] The Finder extension stays sandboxed; Open in VS Code and New File still go through the token-authenticated `kontext://run` URL.
- [ ] No file path, file content, template or token reaches logs, diagnostics, error text or the update channel.
- [ ] All four version fields in `Kontext-Info.plist` and `KontextFinderSync-Info.plist` carry the same version (if metadata changed).
- [ ] Localization still uses an explicit `Bundle` and Russian/English keys stay in parity (if UI strings changed).
- [ ] Visuals and wording follow `DESIGN.md`; shared family files stay identical across the sibling repositories (if the interface changed).
- [ ] User-visible changes are recorded in the `Unreleased` section of `CHANGELOG.md`.
