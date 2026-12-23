# Security Policy

## Reporting a vulnerability

Do not open a public issue for vulnerabilities, leaked credentials, or reports
that contain private data or real file paths.

Use [GitHub private vulnerability reporting](https://github.com/xonika9/kontext-macos/security/advisories/new).
Include:

- the affected area — the `kontext://run` local IPC channel, the Finder
  extension sandbox or its entitlements, shared configuration and templates,
  the update channel, packaging and signing, or the single-instance claim;
- the application version (`CFBundleVersion`) and your macOS version;
- the smallest reproducible example;
- realistic impact and the preconditions it needs;
- a suggested fix, if you have one.

Strip personal file paths, file names, template contents, local tokens and
unrelated personal data from the report before sending it. The project aims to
acknowledge a report within seven days; a fix or disclosure timeline depends on
severity, reproducibility, and whether Sparkle or macOS itself is involved.

## Supported versions

Security fixes target the latest published release. Older versions may get
guidance, but are not maintained as separate branches. Because a published
version is immutable, a fix always ships as a new version.

## Scope

In scope: token authentication and path validation for `kontext://run`, the
Finder extension sandbox, its entitlements and its read-only access to the
shared support directory, atomic configuration writes and template discovery,
clipboard handling, log and error content, the update channel and its
signature verification, the packaging scripts, and the single-instance claim.

Out of scope, though still worth telling us about:

- vulnerabilities in Sparkle, macOS, Finder, or Visual Studio Code — report
  those to their maintainers as well;
- the absence of an Apple Developer ID certificate and notarization. This is a
  documented, deliberate limitation described in the README, not a defect. No
  macOS protection is disabled by it.

## What the project promises

- Copy Path stays local: it writes only to the system pasteboard, only on an
  explicit click, and makes no network request.
- Open in VS Code and New File run only in the host application after the
  command's token has been checked in constant-time comparison against
  `ipc.token` and its target paths have been validated as existing absolute
  paths without traversal.
- The Finder extension remains sandboxed with only the read-only exception for
  `/Library/Application Support/Kontext/`.
- There is no telemetry. The network is used only for optional Sparkle update
  checks over HTTPS, and those requests carry no file paths, file names,
  settings, templates or tokens.
- Update metadata and disk images are fetched over HTTPS only, and the disk
  image is verified by an EdDSA signature before extraction and installation.
- The private signing key exists only in the maintainer's Keychain — never in
  the repository, the artifacts, the logs, or the shipped application.

A report showing that one of these does not hold is exactly the report this
project wants.
