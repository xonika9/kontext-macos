<p align="center">
  <img src="assets/kontext-hero.jpg" alt="Kontext: the full path in one click" width="100%">
</p>

<p align="center">
  Language: <a href="README.md">Русский</a> · <strong>English</strong>
</p>

# Kontext

[![Latest release](https://img.shields.io/github/v/release/xonika9/kontext-macos?label=release)](https://github.com/xonika9/kontext-macos/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/xonika9/kontext-macos/total?label=downloads)](https://github.com/xonika9/kontext-macos/releases)
[![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black?logo=apple&logoColor=white)](#installation)
[![MIT license](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

A Finder utility that adds useful actions on files and folders to the right-click context menu: it copies the full path, opens the selection in Visual Studio Code and optionally creates files from templates.

- Copy Path copies the full path of a file or folder, including the item's own name. With several selected items each path goes on its own line, and right-clicking empty space inside an open folder copies that folder's path.
- Open in VS Code opens the selected files and folders (or the current folder) in Visual Studio Code straight from the top level of the menu. If VS Code is not installed, the item is hidden.
- New File is off by default and can be enabled in Settings. Its submenu holds the built-in text file and Markdown templates plus your own templates. Existing files are never overwritten: the next name becomes `Untitled 2`, `Untitled 3` and so on, and Finder selects the new file right away.
- Lives in the menu bar and stays out of the Dock. Actions can be turned on or off and reordered right inside the menu-bar popover; changes apply in Finder immediately, without a restart.
- The interface, the menu-bar menu and the Finder menu are localized into Russian and English and follow the system language.
- Updates arrive through [Sparkle](https://sparkle-project.org) over HTTPS with EdDSA signature verification.

> I publish field notes on AI models and developer tooling in [Контролируемые галлюцинации](https://t.me/+DOZWlhI4r4EyYjgy), a Russian-language Telegram channel.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/kontext-settings-dark.png">
    <img src="assets/kontext-settings-light.png" alt="Kontext settings: Finder menu actions and the extension status" width="420">
  </picture>
</p>

<p align="center">
  <sub>Pick the actions here. Use them right in Finder.</sub>
</p>

## Installation

Requires macOS 26 or newer on Apple Silicon.

1. Download `Kontext-<version>.dmg` from the [latest release](https://github.com/xonika9/kontext-macos/releases/latest).
2. Open the disk image and drag Kontext into Applications.
3. Launch Kontext from Applications. macOS will refuse the first launch — that is expected, see below.

The application carries a local ad-hoc signature and no Apple Developer ID certificate, so the first launch is unblocked by hand, once:

1. try to open Kontext from Applications;
2. open System Settings → Privacy & Security;
3. under Security, click "Open Anyway" and confirm with your password.

After that it opens on a double click like anything else. The limits of this arrangement are described under [Signing and Gatekeeper](#signing-and-gatekeeper).

After the first launch Kontext registers the Finder extension itself. If Kontext items do not appear in the right-click menu, enable the extension by hand: System Settings → Login Items & Extensions → File Providers / Finder Extensions → Kontext. The "Open System Settings" link in the Kontext popover opens that section, and "Reload" registers the extension again.

Keep Kontext in Applications: updates cannot be installed from a mounted disk image or a quarantined copy, and "Launch at Login" only works for a copy in Applications.

## Usage

The Kontext icon appears in the menu bar. Left-clicking opens the popover anchored under the icon; right-clicking (or Control-clicking) opens a short context menu with the version, "Settings…" (`⌘,`) and "Quit" (`⌘Q`).

In Finder, right-click a file, a folder, several selected items or empty space inside a folder:

- **Copy Path** puts the full path of every selected item on the clipboard. For empty space it copies the open folder's path.
- **Open in VS Code** opens the selection in Visual Studio Code and brings its window to the front. It works when VS Code is installed in `/Applications` or registered with the system.
- **New File** → template creates a file in the target folder: right-clicking a file or a macOS package (such as `.app` or `.xcodeproj`) creates the new file next to it in its folder, right-clicking a folder creates it inside that folder, and right-clicking empty space creates it in the open folder. With several items selected, the target folder comes from the first one. Existing files are never overwritten: a number `2`, `3` and so on is appended until the first free name is found. The created file is selected in Finder immediately.

By default Copy Path and Open in VS Code are enabled, while New File is off.

### Settings

The popover opens when you click the Kontext icon in the menu bar:

- **Finder Menu Actions** — turn actions on or off and arrange them in the order you prefer with the arrow buttons. Next to "Open in VS Code" you can see whether VS Code was found. The "Open Folder" button for custom templates lives here too.
- **Finder Extension** — extension status, the "Reload" button and an "Open System Settings" link. Use the refresh button in the header to recheck status at any time.
- **System** — the Launch at Login switch and the update check. If macOS needs your approval for launch at login, a link to System Settings appears right underneath. Updates show the "Check for Updates" button and the state of the last check.

### Custom templates

Put regular files into `~/Library/Application Support/Kontext/Templates/` — for example `Note.md` or `Letter.txt`. The file name defines the name and extension of the created file, and the contents are copied in full. The template appears in the New File submenu under its own name after the built-in templates, in alphabetical order. Hidden files, symbolic links and nested folders are ignored. The "Open Folder" button in Settings opens this folder.

If the folder already contains `Untitled.md`, the first file created from the built-in Markdown template becomes `Untitled 2.md`, the next one `Untitled 3.md`. The same works for a custom template `Note.md`: `Note.md`, then `Note 2.md` and so on.

Two habits worth knowing in advance:

- **One instance per session.** A second launch opens the running copy's Settings and exits immediately — no second menu bar icon appears.
- **Changes apply in Finder immediately.** A toggle in Settings notifies the Finder extension on its own; there is no need to restart Finder or the Mac. If Finder still shows the old set of items, press "Reload" in the Finder Extension card.

## Updates

The "Check for Updates" button lives in Settings, in the System section; next to it you can see whether a check is running, the latest version is installed, a new version is available or the check failed. Just after launch, update preparation may appear briefly; checking is unavailable until it finishes. Once a day the application quietly checks the channel on its own and never interrupts your work; the update window only opens on an explicit click.

Updates run on [Sparkle](https://sparkle-project.org), the standard update mechanism for macOS applications distributed outside the App Store:

- metadata and the disk image are fetched over HTTPS only;
- the image is verified by an EdDSA signature before it is unpacked, and a modified file is not installed;
- the owner confirms the installation, after which the application relaunches and the Finder extension is registered again for the new version;
- quarantine is cleared from a verified update, so the unblocking step from Installation is not repeated.

Updating is refused while the application runs from a mounted disk image or a quarantined copy: move it to Applications first. The application says so explicitly in that case.

## Privacy

- Everything runs locally: there is no telemetry, analytics, account or advertising. Files, paths and template contents are never sent anywhere.
- The network is used only for optional Sparkle update checks over HTTPS. The request carries no paths, file names, settings, templates or local token.
- Settings, the local token and templates live in `~/Library/Application Support/Kontext/` (`0700` directory): `config.json` and `ipc.token` with permissions `0600`, plus the `Templates/` folder. When a second launch forwards a command to the running copy, a temporary `pending-urls/` queue (`0700` directory, `0600` files) may also hold the local command URL containing paths and the token; the running copy only accepts entries within a 15-second freshness window, while the files themselves are deleted when the queue is drained (on launch or when notified) rather than automatically after 15 seconds.
- If you enable "Launch at Login" for a copy in `/Applications/` or `~/Applications/` and macOS's standard login-item service does not find the app, Kontext falls back to creating `~/Library/LaunchAgents/dev.gotacat.Kontext.plist` (`0600` permissions) and removes it when you turn "Launch at Login" off or when the standard mechanism takes over.
- The Finder extension is sandboxed and reads only settings, the token and templates from `~/Library/Application Support/Kontext/`. Copy Path runs inside the extension and writes to the system pasteboard only on an explicit click; after that the path is available to clipboard managers, Universal Clipboard and other applications.
- Open in VS Code and New File are carried out by the main application after it checks the local token and the paths.

## Signing and Gatekeeper

The project has no Apple Developer ID certificate and no notarization. What follows from that:

| | Current state |
| --- | --- |
| First launch | Gatekeeper blocks the ad-hoc signature; unblocked by hand, once |
| Updates | Verified by EdDSA; quarantine is cleared, so no repeat unblocking |
| What replaces Developer ID | The application trusts only images signed with the owner's private key |
| macOS protections | Nothing is disabled: Gatekeeper, quarantine and signature checks work normally |
| Architecture | Built for Apple Silicon and marked `arm64`; Intel Macs will not receive updates |
| Signing key | Without Developer ID, `SUPublicEDKey` cannot be rotated through an update |

Obtaining a certificate later breaks nothing for installed copies; what changes then is described in [docs/RELEASING.md](docs/RELEASING.md).

## Building from source

The project deliberately stays a compact Swift Package.

```sh
swift build
swift test
scripts/package-app.sh
scripts/smoke-test-app.sh dist/Kontext.app
```

The bundle lands in `dist/Kontext.app`. The smoke test launches the packaged copy in an isolated temporary data directory, so you do not need to quit the installed Kontext. Environment details, working in Xcode and the rules for changes are in [CONTRIBUTING.md](CONTRIBUTING.md); the release process is in [docs/RELEASING.md](docs/RELEASING.md).

## Contributing and security

Bug reports, reproducible compatibility findings and focused improvements are welcome — start with [CONTRIBUTING.md](CONTRIBUTING.md). Report vulnerabilities through [SECURITY.md](SECURITY.md) rather than a public issue. Conduct is covered by the [Code of Conduct](CODE_OF_CONDUCT.md).

Version history lives in [CHANGELOG.md](CHANGELOG.md).

## Related apps

This app has siblings with the same look and habits:

- [Bufer](https://github.com/xonika9/bufer-macos): clipboard history with search, previews and actions.
- [Rusifikator](https://github.com/xonika9/rusifikator-macos): turns a voice transcript into clean Russian prose.

## License

[MIT](LICENSE).
