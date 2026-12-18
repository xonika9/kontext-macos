#!/usr/bin/env python3

import base64
import fcntl
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest


REPOSITORY = Path(__file__).resolve().parent.parent

TEST_MESSAGE = "fixture-disk-image"
TEST_PUBLIC_KEY = "YLwQ19H61z4gE5jHGdvMaaA6cCLUqyGa060rOqyDJng="
TEST_WRONG_PUBLIC_KEY = "NEJLM7VIaGmlmjdaXiluh0dHuPq7WxaTdzZwTBkYqi0="
TEST_SIGNATURE = (
    "ANVQK/g7fLDRv8GY80nnflyAZRhPiiLvXo1rS1lnQ2d4VsGEdJZpLUou0H5zJDvE"
    "wDDgQX9VshrEfCoF5kYhCA=="
)

ENTITLEMENTS = {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.temporary-exception.files.home-relative-path.read-only": [
        "/Library/Application Support/Kontext/",
    ],
}

HOST_VERSION = "26.11.22.1"
EXTENSION_VERSION = "26.11.22.1"
CANONICAL_FEED_URL = (
    "https://github.com/xonika9/kontext-macos/releases/latest/download/appcast.xml"
)

LOCALIZATION_TABLES = {
    ("host", "ru"): '"host.title" = "Контекст";\n',
    ("host", "en"): '"host.title" = "Kontext";\n',
    ("extension", "ru"): '"extension.copy" = "Скопировать путь";\n',
    ("extension", "en"): '"extension.copy" = "Copy Path";\n',
}


class ReleaseScriptTests(unittest.TestCase):
    dmg_name = "Kontext-26.11.22.1.dmg"

    @classmethod
    def setUpClass(cls):
        binaries = tempfile.TemporaryDirectory(prefix="kontext-stub-binaries-")
        cls.addClassCleanup(binaries.cleanup)
        cls.stub_binaries = {}
        source = b"int main(void) { return 0; }\n"
        for name, architecture in (
            ("arm64", "arm64"), ("x86_64", "x86_64"),
        ):
            binary = Path(binaries.name) / name
            subprocess.run(
                ["clang", "-arch", architecture, "-x", "c", "-", "-o", str(binary)],
                input=source, check=True, capture_output=True, timeout=30,
            )
            cls.stub_binaries[architecture] = binary
        sparkle_dylib = Path(binaries.name) / "libSparkleStub.dylib"
        subprocess.run(
            [
                "clang", "-arch", "arm64", "-dynamiclib",
                "-install_name", "@rpath/Sparkle.framework/Versions/B/Sparkle",
                "-x", "c", "-", "-o", str(sparkle_dylib),
            ],
            input=b"void sparkle_stub(void) {}\n",
            check=True, capture_output=True, timeout=30,
        )
        sparkle_caller = (
            b"extern void sparkle_stub(void);\n"
            b"int main(void) { sparkle_stub(); return 0; }\n"
        )
        appex_source = (
            b"extern int NSExtensionMain(void);\n"
            b"int main(void) { return NSExtensionMain(); }\n"
        )
        host_binary = Path(binaries.name) / "host-arm64"
        subprocess.run(
            [
                "clang", "-arch", "arm64", "-x", "c", "-", "-x", "none",
                str(sparkle_dylib),
                "-Wl,-rpath,@executable_path/../Frameworks",
                "-o", str(host_binary),
            ],
            input=sparkle_caller,
            check=True, capture_output=True, timeout=30,
        )
        cls.stub_binaries["host"] = host_binary
        host_no_rpath = Path(binaries.name) / "host-no-rpath"
        subprocess.run(
            [
                "clang", "-arch", "arm64", "-x", "c", "-", "-x", "none",
                str(sparkle_dylib),
                "-o", str(host_no_rpath),
            ],
            input=sparkle_caller,
            check=True, capture_output=True, timeout=30,
        )
        cls.stub_binaries["host-no-rpath"] = host_no_rpath
        host_no_sparkle = Path(binaries.name) / "host-no-sparkle"
        subprocess.run(
            [
                "clang", "-arch", "arm64", "-x", "c", "-",
                "-Wl,-rpath,@executable_path/../Frameworks",
                "-o", str(host_no_sparkle),
            ],
            input=source,
            check=True, capture_output=True, timeout=30,
        )
        cls.stub_binaries["host-no-sparkle"] = host_no_sparkle
        appex_binary = Path(binaries.name) / "appex-arm64"
        subprocess.run(
            [
                "clang", "-arch", "arm64", "-x", "c", "-",
                "-Wl,-undefined,dynamic_lookup", "-o", str(appex_binary),
            ],
            input=appex_source,
            check=True, capture_output=True, timeout=30,
        )
        cls.stub_binaries["appex"] = appex_binary
        appex_with_sparkle = Path(binaries.name) / "appex-with-sparkle"
        subprocess.run(
            [
                "clang", "-arch", "arm64", "-x", "c", "-", "-x", "none",
                str(sparkle_dylib),
                "-Wl,-undefined,dynamic_lookup", "-o", str(appex_with_sparkle),
            ],
            input=(
                b"extern int NSExtensionMain(void);\n"
                b"extern void sparkle_stub(void);\n"
                b"int main(void) { sparkle_stub(); return NSExtensionMain(); }\n"
            ),
            check=True, capture_output=True, timeout=30,
        )
        cls.stub_binaries["appex-with-sparkle"] = appex_with_sparkle
        appex_with_rpath = Path(binaries.name) / "appex-with-rpath"
        subprocess.run(
            [
                "clang", "-arch", "arm64", "-x", "c", "-",
                "-Wl,-rpath,@executable_path/../Frameworks",
                "-Wl,-undefined,dynamic_lookup", "-o", str(appex_with_rpath),
            ],
            input=appex_source,
            check=True, capture_output=True, timeout=30,
        )
        cls.stub_binaries["appex-with-rpath"] = appex_with_rpath
        appex_with_system_rpath = Path(binaries.name) / "appex-with-system-rpath"
        subprocess.run(
            [
                "clang", "-arch", "arm64", "-x", "c", "-",
                "-Wl,-rpath,/usr/lib/swift",
                "-Wl,-undefined,dynamic_lookup", "-o", str(appex_with_system_rpath),
            ],
            input=appex_source,
            check=True, capture_output=True, timeout=30,
        )
        cls.stub_binaries["appex-with-system-rpath"] = appex_with_system_rpath
        appex_with_applescript = Path(binaries.name) / "appex-with-applescript"
        subprocess.run(
            [
                "clang", "-arch", "arm64", "-x", "c", "-",
                "-Wl,-undefined,dynamic_lookup", "-o", str(appex_with_applescript),
            ],
            input=(
                b"extern int NSExtensionMain(void);\n"
                b'extern void *applescript_cls __asm("_OBJC_CLASS_$_NSAppleScript");\n'
                b"int main(void) { return applescript_cls ? NSExtensionMain() : 0; }\n"
            ),
            check=True, capture_output=True, timeout=30,
        )
        cls.stub_binaries["appex-with-applescript"] = appex_with_applescript

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="kontext-release-tests-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.scripts = self.root / "scripts"
        self.scripts.mkdir()
        for name in (
            "release-metadata.sh", "release-checks.sh", "verify-release-artifacts.sh",
            "smoke-test-app.sh", "package-app.sh", "make-dmg.sh",
            "build-release-artifacts.sh",
        ):
            shutil.copy2(REPOSITORY / "scripts" / name, self.scripts / name)
        self.stub_nested_test_runner()
        resources = self.root / "Sources/Kontext/Resources"
        resources.mkdir(parents=True)
        (resources / "Kontext-Info.plist").write_bytes(plistlib.dumps({
            "CFBundleShortVersionString": HOST_VERSION,
            "CFBundleVersion": HOST_VERSION,
            "SUFeedURL": CANONICAL_FEED_URL,
            "SUPublicEDKey": TEST_PUBLIC_KEY,
            "SUEnableAutomaticChecks": True,
            "SUAutomaticallyUpdate": False,
            "SUScheduledCheckInterval": 86400,
            "CFBundleIdentifier": "dev.gotacat.Kontext",
            "CFBundleDisplayName": "Kontext",
            "CFBundleExecutable": "Kontext",
            "CFBundleIconFile": "Kontext.icns",
            "CFBundlePackageType": "APPL",
            "LSUIElement": True,
            "LSMinimumSystemVersion": "26.0",
            "CFBundleURLTypes": [{
                "CFBundleURLName": "dev.gotacat.Kontext.url",
                "CFBundleURLSchemes": ["kontext"],
            }],
        }))
        extension_resources = self.root / "Sources/KontextFinderSync/Resources"
        extension_resources.mkdir(parents=True)
        (extension_resources / "KontextFinderSync-Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "dev.gotacat.Kontext.FinderSync",
            "CFBundleDisplayName": "Kontext",
            "CFBundleExecutable": "KontextFinderSync",
            "CFBundlePackageType": "XPC!",
            "CFBundleShortVersionString": EXTENSION_VERSION,
            "CFBundleVersion": EXTENSION_VERSION,
            "LSMinimumSystemVersion": "26.0",
            "NSExtension": {
                "NSExtensionPointIdentifier": "com.apple.FinderSync",
                "NSExtensionPrincipalClass": "KontextFinderSync",
            },
        }))
        (extension_resources / "KontextFinderSync.entitlements").write_bytes(
            plistlib.dumps(ENTITLEMENTS)
        )
        for language in ("ru", "en"):
            host_lproj = resources / f"{language}.lproj"
            host_lproj.mkdir()
            (host_lproj / "Localizable.strings").write_text(
                LOCALIZATION_TABLES[("host", language)]
            )
            ext_lproj = extension_resources / f"{language}.lproj"
            ext_lproj.mkdir()
            (ext_lproj / "Localizable.strings").write_text(
                LOCALIZATION_TABLES[("extension", language)]
            )
        self.info_plist = resources / "Kontext-Info.plist"
        self.extension_info_plist = extension_resources / "KontextFinderSync-Info.plist"
        self.entitlements_path = extension_resources / "KontextFinderSync.entitlements"
        self.tools = self.root / ".build/artifacts/sparkle/Sparkle/bin"
        self.tools.mkdir(parents=True)
        self.write_executable(self.tools / "sign_update", f'''#!/bin/zsh
[[ "$1" == --verify && "$3" == '{TEST_SIGNATURE}' && "$(<"$2")" == '{TEST_MESSAGE}' ]]
''')

    def stub_nested_test_runner(self):
        self.write_executable(
            self.scripts / "test-release-scripts.py", "#!/usr/bin/env python3\n"
        )

    def write_executable(self, path, text):
        path.write_text(text)
        path.chmod(0o755)

    def run_script(self, name, *arguments, env=None):
        return subprocess.run(
            ["/bin/zsh", str(self.scripts / name), *map(str, arguments)],
            cwd=self.root, env=env, text=True, capture_output=True, timeout=20,
        )

    def run_codesign(self, *arguments):
        result = subprocess.run(
            ["codesign", *map(str, arguments)],
            text=True, capture_output=True, timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def sign_appex(self, app, entitlements_path=None):
        appex = app / "Contents/PlugIns/KontextFinderSync.appex"
        self.run_codesign(
            "--force", "--sign", "-", "--timestamp=none",
            "--entitlements", entitlements_path or self.entitlements_path,
            appex,
        )

    def sign_framework(self, framework):
        xpc_dir = framework / "Versions/B/XPCServices"
        if xpc_dir.exists():
            for xpc in sorted(xpc_dir.glob("*.xpc")):
                self.run_codesign(
                    "--force", "--sign", "-", "--timestamp=none",
                    "--options", "runtime", xpc,
                )
        autoupdate = framework / "Versions/B/Autoupdate"
        if autoupdate.exists():
            self.run_codesign(
                "--force", "--sign", "-", "--timestamp=none",
                "--options", "runtime", autoupdate,
            )
        self.run_codesign("--force", "--sign", "-", "--timestamp=none", framework)

    def sign(self, app):
        framework = app / "Contents/Frameworks/Sparkle.framework"
        if framework.exists():
            self.sign_framework(framework)
        appex = app / "Contents/PlugIns/KontextFinderSync.appex"
        if appex.exists():
            self.sign_appex(app)
        self.run_codesign("--force", "--sign", "-", "--timestamp=none", app)

    def add_sparkle_xpc_helpers(self, framework):
        for exec_name in ("Downloader", "Installer"):
            xpc = framework / "Versions/B/XPCServices" / f"{exec_name}.xpc"
            (xpc / "Contents/MacOS").mkdir(parents=True)
            shutil.copyfile(self.stub_binaries["arm64"], xpc / "Contents/MacOS" / exec_name)
            (xpc / "Contents/MacOS" / exec_name).chmod(0o755)
            (xpc / "Contents/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": f"fixture.Sparkle.{exec_name}",
                "CFBundleExecutable": exec_name,
                "CFBundlePackageType": "XPC!",
                "CFBundleShortVersionString": "1.0",
                "CFBundleVersion": "1",
            }))

    def new_bundle(self, name="Kontext"):
        app = self.root / "bundles" / f"{name}.app"
        app.parent.mkdir(parents=True, exist_ok=True)
        contents = app / "Contents"
        framework = contents / "Frameworks/Sparkle.framework"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        (framework / "Versions/B/Resources").mkdir(parents=True)
        self.add_sparkle_xpc_helpers(framework)
        values = plistlib.loads(self.info_plist.read_bytes())
        shutil.copyfile(self.stub_binaries["host"], contents / "MacOS/Kontext")
        (contents / "MacOS/Kontext").chmod(0o755)
        nested = framework / "Versions/B/Sparkle"
        shutil.copyfile(self.stub_binaries["arm64"], nested)
        nested.chmod(0o755)
        autoupdate = framework / "Versions/B/Autoupdate"
        shutil.copyfile(self.stub_binaries["arm64"], autoupdate)
        autoupdate.chmod(0o755)
        (contents / "Info.plist").write_bytes(plistlib.dumps(values))
        (contents / "Resources/Kontext.icns").write_bytes(b"fixture icon\n")
        for language in ("ru", "en"):
            language_dir = contents / f"Resources/{language}.lproj"
            language_dir.mkdir()
            (language_dir / "Localizable.strings").write_text(
                LOCALIZATION_TABLES[("host", language)]
            )
        (framework / "Versions/Current").symlink_to("B")
        (framework / "Sparkle").symlink_to("Versions/Current/Sparkle")
        (framework / "Resources").symlink_to("Versions/Current/Resources")
        (framework / "Autoupdate").symlink_to("Versions/Current/Autoupdate")
        (framework / "Versions/B/Resources/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "fixture.Sparkle",
            "CFBundleExecutable": "Sparkle",
            "CFBundlePackageType": "FMWK",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        }))
        appex = contents / "PlugIns/KontextFinderSync.appex"
        (appex / "Contents/MacOS").mkdir(parents=True)
        (appex / "Contents/Resources").mkdir()
        shutil.copyfile(
            self.stub_binaries["appex"],
            appex / "Contents/MacOS/KontextFinderSync",
        )
        (appex / "Contents/MacOS/KontextFinderSync").chmod(0o755)
        (appex / "Contents/Info.plist").write_bytes(
            self.extension_info_plist.read_bytes()
        )
        for language in ("ru", "en"):
            language_dir = appex / f"Contents/Resources/{language}.lproj"
            language_dir.mkdir()
            (language_dir / "Localizable.strings").write_text(
                LOCALIZATION_TABLES[("extension", language)]
            )
        self.sign(app)
        return app

    def run_static_smoke(self, app, env=None):
        run_env = dict(os.environ if env is None else env, KONTEXT_SMOKE_STATIC_ONLY="1")
        return self.run_script("smoke-test-app.sh", app, env=run_env)

    def update_info(self, app, **changes):
        info = app / "Contents/Info.plist"
        values = plistlib.loads(info.read_bytes())
        values.update(changes)
        info.write_bytes(plistlib.dumps(values))
        self.sign(app)

    def update_extension_info(self, app, **changes):
        info = app / "Contents/PlugIns/KontextFinderSync.appex/Contents/Info.plist"
        values = plistlib.loads(info.read_bytes())
        values.update(changes)
        info.write_bytes(plistlib.dumps(values))
        self.sign(app)

    def appcast_xml(self, directory, signature=TEST_SIGNATURE):
        length = (directory / self.dmg_name).stat().st_size
        repository_url = "https://github.com/xonika9/kontext-macos"
        url = (
            f"{repository_url}/releases/download/v26.11.22.1/"
            f"Kontext-26.11.22.1.dmg"
        )
        return f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Kontext</title>
    <link>{repository_url}</link>
    <sparkle:releaseNotesLink>{repository_url}/blob/main/CHANGELOG.md</sparkle:releaseNotesLink>
    <item>
      <title>Kontext 26.11.22.1</title>
      <sparkle:version>26.11.22.1</sparkle:version>
      <sparkle:shortVersionString>26.11.22.1</sparkle:shortVersionString>
      <enclosure url="{url}" length="{length}" type="application/octet-stream" sparkle:edSignature="{signature}" />
    </item>
  </channel>
</rss>
'''

    def write_checksums(self, directory, order=None):
        names = order or (self.dmg_name, "appcast.xml")
        paths = {
            self.dmg_name: directory / self.dmg_name,
            "appcast.xml": directory / "appcast.xml",
        }
        (directory / "SHA256SUMS").write_text("".join(
            hashlib.sha256(paths[name].read_bytes()).hexdigest() + "  " + name + "\n"
            for name in names
        ))

    def write_appcast(self, directory, xml):
        (directory / "appcast.xml").write_text(xml)
        self.write_checksums(directory)

    def make_artifacts(self, directory, signature=TEST_SIGNATURE):
        directory.mkdir(parents=True, exist_ok=True)
        (directory / self.dmg_name).write_text(TEST_MESSAGE)
        self.write_appcast(directory, self.appcast_xml(directory, signature=signature))

    def artifact_modes(self):
        local = self.root / "dist/release"
        downloaded = self.root / "downloaded release"
        self.make_artifacts(local)
        (local / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        self.make_artifacts(downloaded)
        return (
            ("local", local, ()),
            ("downloaded", downloaded, (downloaded,)),
        )

    def assert_verification_fails_in_both_modes(self, mutate, reason):
        for mode, directory, arguments in self.artifact_modes():
            with self.subTest(mode=mode):
                mutate(directory)
                result = self.run_script("verify-release-artifacts.sh", *arguments)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(reason, result.stderr)

    def prepare_release_check_repo(self, swift_script="#!/bin/sh\nexit 0\n",
                                   write_changelog=True):
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        if write_changelog:
            (self.root / "CHANGELOG.md").write_text(
                "## 26.11.22.1 — 2026-11-22\n\nFixture notes.\n"
            )
        fake_bin = self.root / "bin"
        fake_bin.mkdir(exist_ok=True)
        self.write_executable(fake_bin / "swift", swift_script)
        for name in (
            "package-app.sh", "smoke-test-app.sh", "build-release-artifacts.sh",
        ):
            self.write_executable(self.scripts / name, "#!/bin/sh\nexit 0\n")
        return fake_bin

    def test_secret_scan_reports_files_without_disclosing_matching_text(self):
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n'
        )
        candidate = self.root / "candidate.txt"
        candidate.write_text("")
        subprocess.run(["git", "add", "candidate.txt"], cwd=self.root, check=True)
        env = dict(
            os.environ,
            PATH=str(fake_bin) + os.pathsep + os.environ["PATH"],
            BUILD_MARKER=str(build_marker),
        )
        for marker in (
            "sk-" + "A" * 24,
            "sk-proj-" + "A" * 24,
            "sk-ant-" + "B" * 24,
            "ghp_" + "B" * 24,
            "github_pat_" + "C" * 24,
            "-----BEGIN RSA " + "PRIVATE KEY-----",
        ):
            with self.subTest(prefix=marker[:3]):
                candidate.write_text(marker + "\n")
                result = self.run_script("release-checks.sh", env=env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("candidate.txt", result.stderr)
                self.assertNotIn(marker, result.stdout + result.stderr)
                self.assertFalse(build_marker.exists())
        candidate.write_text("ordinary text\n")
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        build_marker.unlink()
        self.write_executable(
            fake_bin / "git", "#!/bin/sh\necho 'untrusted scanner diagnostic' >&2\nexit 2\n"
        )
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("exit 2", result.stderr)
        self.assertNotIn("untrusted scanner diagnostic", result.stdout + result.stderr)
        self.assertFalse(build_marker.exists())

    def test_untracked_source_is_scanned_but_ignored_directories_pass(self):
        (self.root / ".gitignore").write_text(".build/\ndist/\n")
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n'
        )
        env = dict(
            os.environ,
            PATH=str(fake_bin) + os.pathsep + os.environ["PATH"],
            BUILD_MARKER=str(build_marker),
        )
        (self.root / ".build").mkdir(exist_ok=True)
        (self.root / ".build/leak.txt").write_text("sk-" + "D" * 24 + "\n")
        (self.root / "dist").mkdir(exist_ok=True)
        (self.root / "dist/leak.txt").write_text("ghp_" + "E" * 24 + "\n")

        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        for path_text in (
            "Sources/Kontext/NewFile.swift",
            "docs/research/2026-12-15-new/notes.md",
        ):
            with self.subTest(path=path_text):
                path = self.root / path_text
                path.parent.mkdir(parents=True, exist_ok=True)
                marker = "sk-proj-" + "F" * 24
                path.write_text(marker + "\n")
                build_marker.unlink(missing_ok=True)
                result = self.run_script("release-checks.sh", env=env)
                path.unlink()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(path_text, result.stderr)
                self.assertNotIn(marker, result.stdout + result.stderr)
                self.assertFalse(build_marker.exists())

    def test_hygiene_scan_rejects_private_key_exports_and_local_paths_without_disclosure(self):
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n'
        )
        env = dict(
            os.environ,
            PATH=str(fake_bin) + os.pathsep + os.environ["PATH"],
            BUILD_MARKER=str(build_marker),
        )
        key_32 = base64.b64encode(bytes(range(32))).decode()
        key_96 = base64.b64encode(bytes(range(96))).decode()
        local_user = "al" + "ice"
        local_path = f"/Users/{local_user}/Documents/notes.md"

        cases = (
            ("32-byte-key", key_32, "private-key-export", key_32),
            ("96-byte-key", key_96, "private-key-export", key_96),
            ("local-home-path", f"path = {local_path}", "local-home-path", local_user),
        )
        for tracked in (True, False):
            rel_path = "tracked-hygiene.txt" if tracked else "docs/untracked-hygiene.md"
            target = self.root / rel_path
            target.parent.mkdir(parents=True, exist_ok=True)
            if tracked:
                target.write_text("clean\n")
                subprocess.run(["git", "add", rel_path], cwd=self.root, check=True)
            for label, payload, category, secret_fragment in cases:
                with self.subTest(tracked=tracked, label=label):
                    build_marker.unlink(missing_ok=True)
                    target.write_text(f"header\n{payload}\n")
                    result = self.run_script("release-checks.sh", env=env)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(f"{rel_path}:2: {category}", result.stderr)
                    self.assertNotIn(secret_fragment, result.stdout + result.stderr)
                    self.assertFalse(build_marker.exists())
            if tracked:
                target.write_text("clean\n")
            else:
                target.unlink()

    def test_hygiene_scan_skips_gitignored_files_and_directories(self):
        (self.root / ".gitignore").write_text(".build/\ndist/\n*.local\n")
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n'
        )
        env = dict(
            os.environ,
            PATH=str(fake_bin) + os.pathsep + os.environ["PATH"],
            BUILD_MARKER=str(build_marker),
        )
        (self.root / ".build").mkdir(exist_ok=True)
        (self.root / ".build/exported.key").write_text(
            base64.b64encode(bytes(range(32))).decode() + "\n"
        )
        (self.root / "dist").mkdir(exist_ok=True)
        (self.root / "dist/legacy.key").write_text(
            base64.b64encode(bytes(range(96))).decode() + "\n"
        )
        local_user = "al" + "ice"
        (self.root / "scratch.local").write_text(
            f"/Users/{local_user}/Documents/private.txt\n"
        )

        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

    def test_hygiene_scan_allows_public_key_placeholders_and_long_swift_identifiers(self):
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n'
        )
        env = dict(
            os.environ,
            PATH=str(fake_bin) + os.pathsep + os.environ["PATH"],
            BUILD_MARKER=str(build_marker),
        )
        swift_name_43 = "testSecondaryInstanceForwardsURLToPrimaryXX"
        self.assertEqual(len(swift_name_43), 43)
        swift_name_128 = "test" + "LongSwiftIdentifier" * 6 + "EndPadding"
        self.assertEqual(len(swift_name_128), 128)

        sample = self.root / "Tests/SampleTests.swift"
        sample.parent.mkdir(parents=True, exist_ok=True)
        sample.write_text(
            f'let publicKey = "{TEST_PUBLIC_KEY}"\n'
            'let examplePath = "/Users/example/Documents/projects/agent-skills"\n'
            'let placeholderPath = "/Users/<user>/Documents/notes.md"\n'
            f"func {swift_name_43}() {{}}\n"
            f"func {swift_name_128}() {{}}\n"
        )
        subprocess.run(["git", "add", "Tests/SampleTests.swift"], cwd=self.root, check=True)

        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

    def test_release_script_test_failure_blocks_continuation(self):
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n'
        )
        self.write_executable(
            self.scripts / "test-release-scripts.py",
            "#!/usr/bin/env python3\nimport sys\nsys.exit(7)\n",
        )
        result = self.run_script("release-checks.sh", env=dict(
            os.environ,
            PATH=str(fake_bin) + os.pathsep + os.environ["PATH"],
            BUILD_MARKER=str(build_marker),
        ))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(build_marker.exists())

    def test_release_script_regression_stage_runs_once(self):
        fake_bin = self.prepare_release_check_repo()
        counter = self.root / "release-tests-runs.txt"
        (self.scripts / "test-release-scripts.py").write_text(
            "#!/usr/bin/env python3\n"
            "from pathlib import Path\n"
            f"counter = Path({str(counter)!r})\n"
            "with counter.open('a') as stream:\n"
            "    stream.write('run\\n')\n"
        )
        result = self.run_script("release-checks.sh", env=dict(
            os.environ, PATH=str(fake_bin) + os.pathsep + os.environ["PATH"]
        ))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(counter.read_text().splitlines(), ["run"])

    def test_release_checks_forces_full_smoke_test_even_when_static_only_is_inherited(self):
        fake_bin = self.prepare_release_check_repo()
        smoke_env_log = self.root / "smoke-static-only.txt"
        artifacts_marker = self.root / "artifacts-ran"
        self.write_executable(
            self.scripts / "smoke-test-app.sh",
            "#!/bin/sh\n"
            "printf '%s\\n' \"${KONTEXT_SMOKE_STATIC_ONLY-<unset>}\" > \"$SMOKE_ENV_LOG\"\n"
            "if [ \"${SMOKE_SHOULD_FAIL:-0}\" = \"1\" ]; then\n"
            "  echo 'full smoke test failed' >&2\n"
            "  exit 1\n"
            "fi\n"
            "exit 0\n",
        )
        self.write_executable(
            self.scripts / "build-release-artifacts.sh",
            "#!/bin/sh\ntouch \"$ARTIFACTS_MARKER\"\nexit 0\n",
        )
        env = dict(
            os.environ,
            PATH=str(fake_bin) + os.pathsep + os.environ["PATH"],
            KONTEXT_SMOKE_STATIC_ONLY="1",
            SMOKE_ENV_LOG=str(smoke_env_log),
            ARTIFACTS_MARKER=str(artifacts_marker),
        )

        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(smoke_env_log.read_text().strip(), "0")
        self.assertTrue(artifacts_marker.exists())

        smoke_env_log.unlink()
        artifacts_marker.unlink()
        failing = self.run_script(
            "release-checks.sh",
            env=dict(env, SMOKE_SHOULD_FAIL="1"),
        )
        self.assertNotEqual(failing.returncode, 0)
        self.assertEqual(smoke_env_log.read_text().strip(), "0")
        self.assertIn("full smoke test failed", failing.stderr)
        self.assertFalse(artifacts_marker.exists())

    def check_version(self, short, canonical, heading,
                      extension_short=None, extension_canonical=None):
        extension_short = short if extension_short is None else extension_short
        extension_canonical = (
            canonical if extension_canonical is None else extension_canonical
        )
        values = plistlib.loads(self.info_plist.read_bytes())
        values.update(CFBundleShortVersionString=short, CFBundleVersion=canonical)
        self.info_plist.write_bytes(plistlib.dumps(values))
        extension_values = plistlib.loads(self.extension_info_plist.read_bytes())
        extension_values.update(
            CFBundleShortVersionString=extension_short,
            CFBundleVersion=extension_canonical,
        )
        self.extension_info_plist.write_bytes(plistlib.dumps(extension_values))
        (self.root / "CHANGELOG.md").write_text(heading + "\n\nFixture notes.\n")
        return self.run_release_checks()

    def run_release_checks(self):
        fake_bin = self.prepare_release_check_repo(write_changelog=False)
        return self.run_script("release-checks.sh", env=dict(
            os.environ, PATH=str(fake_bin) + os.pathsep + os.environ["PATH"]))

    def test_calendar_version_is_accepted_only_when_fields_and_changelog_agree(self):
        for version, date in (("26.11.22.1", "2026-11-22"), ("27.1.5.12", "2027-01-05")):
            with self.subTest(version=version):
                result = self.check_version(version, version, f"## {version} — {date}")
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for short, canonical, date, message in (
            ("1.6", "1.6.0", "2026-11-22", "YY.M.D.N"),
            ("26.01.5.1", "26.01.5.1", "2026-01-05", "YY.M.D.N"),
            ("26.11.22.0", "26.11.22.0", "2026-11-22", "YY.M.D.N"),
            ("26.2.30.1", "26.2.30.1", "2026-02-30", "valid date"),
            ("26.11.22", "26.11.22.1", "2026-11-22", "disagree"),
            ("26.11.22.1", "26.11.22.1", "2026-11-21", "CHANGELOG.md"),
        ):
            with self.subTest(short=short, canonical=canonical, date=date):
                result = self.check_version(short, canonical, f"## {canonical} — {date}")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_release_checks_rejects_extension_version_mismatch(self):
        cases = (
            (
                "extension-short",
                "26.11.22.1", "26.11.22.1",
                "26.11.21.1", "26.11.22.1",
                "FinderSync CFBundleShortVersionString",
            ),
            (
                "extension-build",
                "26.11.22.1", "26.11.22.1",
                "26.11.22.1", "26.11.22.2",
                "FinderSync CFBundleVersion",
            ),
            (
                "extension-internal-disagreement",
                "26.11.22.1", "26.11.22.1",
                "26.11.22.2", "26.11.22.1",
                "FinderSync CFBundleShortVersionString",
            ),
        )
        for name, short, canonical, ext_short, ext_canonical, message in cases:
            with self.subTest(case=name):
                result = self.check_version(
                    short, canonical,
                    "## 26.11.22.1 — 2026-11-22",
                    extension_short=ext_short,
                    extension_canonical=ext_canonical,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_release_checks_rejects_invalid_changelog_sections(self):
        cases = (
            ("lookalike", "## 26x11x22x1 — 2026-11-22\n\nFixture notes.\n", "CHANGELOG.md"),
            (
                "duplicate",
                "## 26.11.22.1 — 2026-11-22\n\nFirst.\n\n"
                "## 26.11.22.1 — 2026-11-22\n\nSecond.\n",
                "duplicate",
            ),
            ("missing", "## 26.11.21.1 — 2026-11-21\n\nOlder.\n", "CHANGELOG.md"),
            (
                "empty",
                "## 26.11.22.1 — 2026-11-22\n\n"
                "## 26.11.21.1 — 2026-11-21\n\nOlder.\n",
                "empty",
            ),
            (
                "subheadings-only",
                "## 26.11.22.1 — 2026-11-22\n\n"
                "### Added\n\n### Changed\n\n### Fixed\n\n### Removed\n\n"
                "## 26.11.21.1 — 2026-11-21\n\nOlder.\n",
                "empty",
            ),
            (
                "comments-and-subheadings",
                "## 26.11.22.1 — 2026-11-22\n\n"
                "### Added <!-- placeholder -->\n\n"
                "<!--\n- Draft bullet inside comment\n-->\n\n"
                "#### Details\n\n"
                "## 26.11.21.1 — 2026-11-21\n\nOlder.\n",
                "empty",
            ),
        )
        for name, changelog, message in cases:
            with self.subTest(name=name):
                (self.root / "CHANGELOG.md").write_text(changelog)
                result = self.run_release_checks()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_extract_release_notes_requires_substantive_content_and_preserves_formatting(self):
        def run_extract():
            return subprocess.run(
                [
                    "/bin/zsh", "-c",
                    "source scripts/release-metadata.sh; extract_release_notes",
                ],
                cwd=self.root, text=True, capture_output=True, timeout=20,
            )

        rejected = (
            (
                "empty-subheadings",
                "## 26.11.22.1 — 2026-11-22\n\n"
                "### Added\n\n### Changed\n\n#### Sub\n\n### Removed\n\n"
                "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n",
            ),
            (
                "single-line-comment",
                "## 26.11.22.1 — 2026-11-22\n\n"
                "<!-- release notes TBD -->\n\n"
                "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n",
            ),
            (
                "multiline-comment",
                "## 26.11.22.1 — 2026-11-22\n\n"
                "<!--\n- Hidden bullet\n### Hidden heading\n-->\n\n"
                "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n",
            ),
            (
                "subheadings-and-comments",
                "## 26.11.22.1 — 2026-11-22\n\n"
                "<!-- top comment -->\n"
                "### Главное <!-- inline comment -->\n\n"
                "<!--\n- Commented out item\n-->\n\n"
                "### Установка и обновление\n\n"
                "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n",
            ),
        )
        for name, changelog in rejected:
            with self.subTest(rejected=name):
                (self.root / "CHANGELOG.md").write_text(changelog)
                result = run_extract()
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")
                self.assertIn("empty", result.stderr)

        expected_body = (
            "\n"
            "### Главное\n"
            "\n"
            "<!-- internal note -->\n"
            "- First item with `code`.\n"
            "  - Indented detail.\n"
            "\n"
            "### Fixed"
        )
        (self.root / "CHANGELOG.md").write_text(
            "## Unreleased\n\n- Unreleased item.\n\n"
            f"## 26.11.22.1 — 2026-11-22\n{expected_body}\n\n"
            "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n"
        )
        result = run_extract()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout, expected_body + "\n")
        self.assertNotIn("Unreleased", result.stdout)
        self.assertNotIn("Older note.", result.stdout)

        trailing_body = "\n<!--\ncomment\n--> - Added after comment."
        (self.root / "CHANGELOG.md").write_text(
            f"## 26.11.22.1 — 2026-11-22\n{trailing_body}\n"
        )
        result = run_extract()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout, trailing_body + "\n")

    def test_build_release_artifacts_rejects_bad_changelog_before_touching_artifacts(self):
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        self.write_executable(self.tools / "generate_appcast", '''#!/bin/zsh
print '<appcast/>' > "${@: -1}/appcast.xml"
''')
        self.write_executable(self.scripts / "make-dmg.sh", '''#!/bin/zsh
source "${0:A:h}/release-metadata.sh"
print -r -- fixture-disk-image > "$dmg_path"
''')
        self.write_executable(
            self.scripts / "verify-release-artifacts.sh", "#!/bin/sh\nexit 0\n"
        )
        artifacts = self.root / "dist/release"

        (self.root / "CHANGELOG.md").write_text(
            "## Unreleased\n\nUnreleased notes.\n\n"
            "## 26.11.22.1 — 2026-11-22\n\nFixture release notes.\n\n"
            "## 26.11.21.1 — 2026-11-21\n\nOlder notes.\n"
        )
        result = self.run_script("build-release-artifacts.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        notes = (artifacts / "RELEASE_NOTES.md").read_text()
        self.assertIn("Fixture release notes.", notes)
        self.assertNotIn("Older notes.", notes)
        self.assertNotIn("Unreleased", notes)

        cases = (
            ("lookalike", "## 26x11x22x1 — 2026-11-22\n\nLookalike notes.\n", "CHANGELOG.md"),
            (
                "duplicate",
                "## 26.11.22.1 — 2026-11-22\n\nFirst.\n\n"
                "## 26.11.22.1 — 2026-11-22\n\nSecond.\n",
                "duplicate",
            ),
            ("wrong date", "## 26.11.22.1 — 2026-11-21\n\nWrong date notes.\n", "2026-11-22"),
            ("missing", "## 26.11.21.1 — 2026-11-21\n\nOlder notes.\n", "CHANGELOG.md"),
            (
                "empty",
                "## 26.11.22.1 — 2026-11-22\n\n"
                "## 26.11.21.1 — 2026-11-21\n\nOlder notes.\n",
                "empty",
            ),
            (
                "subheadings-only",
                "## 26.11.22.1 — 2026-11-22\n\n"
                "### Added\n\n### Fixed\n\n"
                "## 26.11.21.1 — 2026-11-21\n\nOlder notes.\n",
                "empty",
            ),
        )
        for name, changelog, message in cases:
            with self.subTest(name=name):
                shutil.rmtree(artifacts, ignore_errors=True)
                artifacts.mkdir(parents=True)
                sentinel = artifacts / "sentinel.txt"
                sentinel.write_text("keep me\n")
                (self.root / "CHANGELOG.md").write_text(changelog)
                result = self.run_script("build-release-artifacts.sh")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertEqual(sentinel.read_text(), "keep me\n")
                self.assertEqual(
                    sorted(path.name for path in artifacts.iterdir()), ["sentinel.txt"]
                )

    def test_build_release_artifacts_rejects_extension_version_mismatch_before_changelog(self):
        self.write_executable(
            self.tools / "generate_appcast", "#!/bin/sh\nexit 0\n"
        )
        self.write_executable(
            self.scripts / "verify-release-artifacts.sh", "#!/bin/sh\nexit 0\n"
        )
        extension_values = plistlib.loads(self.extension_info_plist.read_bytes())
        extension_values["CFBundleVersion"] = "26.11.22.2"
        self.extension_info_plist.write_bytes(plistlib.dumps(extension_values))
        artifacts = self.root / "dist/release"
        artifacts.mkdir(parents=True)
        sentinel = artifacts / "sentinel.txt"
        sentinel.write_text("keep me\n")
        result = self.run_script("build-release-artifacts.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("FinderSync CFBundleVersion", result.stderr)
        self.assertEqual(sentinel.read_text(), "keep me\n")
        self.assertEqual(
            sorted(path.name for path in artifacts.iterdir()), ["sentinel.txt"]
        )

    def snapshot_directory_hashes(self, directory):
        return {
            str(path.relative_to(directory)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted(directory.rglob("*"))
            if path.is_file()
        }

    def install_dist_app(self):
        source_app = self.root / "bundles/dist-source.app"
        if source_app.exists():
            shutil.rmtree(source_app)
        app = self.new_bundle("dist-source")
        dist_app = self.root / "dist/Kontext.app"
        dist_app.parent.mkdir(parents=True, exist_ok=True)
        if dist_app.exists():
            shutil.rmtree(dist_app)
        shutil.copytree(app, dist_app, symlinks=True)
        return dist_app

    def make_previous_release_set(self):
        artifacts = self.root / "dist/release"
        if artifacts.exists():
            shutil.rmtree(artifacts)
        artifacts.mkdir(parents=True)
        (artifacts / "Kontext-26.11.21.1.dmg").write_text("previous-dmg-payload")
        (artifacts / "appcast.xml").write_text("<rss>previous-appcast</rss>\n")
        (artifacts / "SHA256SUMS").write_text("0" * 64 + "  Kontext-26.11.21.1.dmg\n")
        (artifacts / "RELEASE_NOTES.md").write_text("Previous release notes.\n")
        return artifacts, self.snapshot_directory_hashes(artifacts)

    def prepare_staged_build_stubs(self, hdiutil_marker=None):
        (self.root / "CHANGELOG.md").write_text(
            "## 26.11.22.1 — 2026-11-22\n\nNew staged release notes.\n"
        )
        fake_bin = self.root / "fake-bin"
        fake_bin.mkdir(exist_ok=True)
        marker_line = f'touch "{hdiutil_marker}"\n' if hdiutil_marker else ""
        self.write_executable(
            fake_bin / "hdiutil",
            f'''#!/bin/zsh
{marker_line}if [[ "$1" == "create" ]]; then
  printf '%s' '{TEST_MESSAGE}' > "${{@: -1}}"
  exit 0
fi
if [[ "$1" == "verify" ]]; then
  [[ -f "${{@: -1}}" ]]
  exit $?
fi
exit 1
''',
        )
        self.write_executable(
            self.tools / "generate_appcast",
            f'''#!/bin/zsh
target="${{@: -1}}"
dmg="$target/{self.dmg_name}"
length=$(stat -f%z "$dmg")
cat > "$target/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Kontext</title>
    <link>https://github.com/xonika9/kontext-macos</link>
    <sparkle:releaseNotesLink>https://github.com/xonika9/kontext-macos/blob/main/CHANGELOG.md</sparkle:releaseNotesLink>
    <item>
      <title>Kontext 26.11.22.1</title>
      <sparkle:version>26.11.22.1</sparkle:version>
      <sparkle:shortVersionString>26.11.22.1</sparkle:shortVersionString>
      <enclosure url="https://github.com/xonika9/kontext-macos/releases/download/v26.11.22.1/{self.dmg_name}" length="$length" type="application/octet-stream" sparkle:edSignature="{TEST_SIGNATURE}" />
    </item>
  </channel>
</rss>
EOF
''',
        )
        return fake_bin

    def assert_no_staging_leftovers(self):
        dist = self.root / "dist"
        if not dist.exists():
            return
        leftovers = [
            entry.name for entry in dist.iterdir()
            if entry.name.startswith((".release-staging.", ".release-backup."))
        ]
        self.assertEqual(leftovers, [])

    def test_make_dmg_rejects_stale_and_broken_app_before_creating_dmg(self):
        hdiutil_marker = self.root / "hdiutil-ran"
        fake_bin = self.prepare_staged_build_stubs(hdiutil_marker=hdiutil_marker)
        env = dict(os.environ, PATH=str(fake_bin) + os.pathsep + os.environ["PATH"])

        # Missing app bundle
        result = self.run_script("make-dmg.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Application bundle is missing", result.stderr)
        self.assertFalse(hdiutil_marker.exists())

        # Stale host version
        dist_app = self.install_dist_app()
        self.update_info(
            dist_app,
            CFBundleShortVersionString="26.11.21.1",
            CFBundleVersion="26.11.21.1",
        )
        result = self.run_script("make-dmg.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("26.11.21.1", result.stderr)
        self.assertFalse(hdiutil_marker.exists())

        # Stale extension version
        dist_app = self.install_dist_app()
        self.update_extension_info(
            dist_app,
            CFBundleShortVersionString="26.11.21.1",
            CFBundleVersion="26.11.21.1",
        )
        result = self.run_script("make-dmg.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("FinderSync", result.stderr)
        self.assertFalse(hdiutil_marker.exists())

        # Static bundle check failure (extra unexpected resource)
        dist_app = self.install_dist_app()
        (dist_app / "Contents/Resources/Unexpected.txt").write_text("stale\n")
        self.sign(dist_app)
        result = self.run_script("make-dmg.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Host Contents/Resources", result.stderr)
        self.assertFalse(hdiutil_marker.exists())

        # Valid app bundle succeeds
        self.install_dist_app()
        result = self.run_script("make-dmg.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(hdiutil_marker.exists())
        self.assertEqual(
            (self.root / "dist/release" / self.dmg_name).read_text(), TEST_MESSAGE
        )

    def test_build_release_artifacts_atomic_staging_preserves_previous_on_every_failure(self):
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        self.install_dist_app()
        fake_bin = self.prepare_staged_build_stubs()
        base_env = dict(os.environ, PATH=str(fake_bin) + os.pathsep + os.environ["PATH"])

        # 1. Missing required tool (sign_update)
        artifacts, before = self.make_previous_release_set()
        sign_update_backup = (self.tools / "sign_update").read_text()
        (self.tools / "sign_update").unlink()
        result = self.run_script("build-release-artifacts.sh", env=base_env)
        self.write_executable(self.tools / "sign_update", sign_update_backup)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("sign_update", result.stderr)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

        # 2. Missing required tool (hdiutil)
        artifacts, before = self.make_previous_release_set()
        minimal_bin = self.root / "minimal-bin"
        minimal_bin.mkdir()
        for tool in ("git", "shasum", "ditto", "mktemp", "install", "rm", "mv", "awk", "date"):
            resolved = shutil.which(tool)
            if resolved:
                os.symlink(resolved, minimal_bin / tool)
        result = self.run_script(
            "build-release-artifacts.sh",
            env=dict(os.environ, PATH=str(minimal_bin)),
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("hdiutil", result.stderr)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

        # 3. Stale dist/Kontext.app version
        artifacts, before = self.make_previous_release_set()
        dist_app = self.install_dist_app()
        self.update_info(
            dist_app,
            CFBundleShortVersionString="26.11.21.1",
            CFBundleVersion="26.11.21.1",
        )
        result = self.run_script("build-release-artifacts.sh", env=base_env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("26.11.21.1", result.stderr)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()
        self.install_dist_app()

        # 4. Failure during DMG creation
        artifacts, before = self.make_previous_release_set()
        hdiutil_backup = (fake_bin / "hdiutil").read_text()
        self.write_executable(fake_bin / "hdiutil", "#!/bin/sh\nexit 1\n")
        result = self.run_script("build-release-artifacts.sh", env=base_env)
        self.write_executable(fake_bin / "hdiutil", hdiutil_backup)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

        # 5. Failure during generate_appcast (produces no appcast.xml)
        artifacts, before = self.make_previous_release_set()
        appcast_backup = (self.tools / "generate_appcast").read_text()
        self.write_executable(self.tools / "generate_appcast", "#!/bin/sh\nexit 0\n")
        result = self.run_script("build-release-artifacts.sh", env=base_env)
        self.write_executable(self.tools / "generate_appcast", appcast_backup)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("appcast.xml", result.stderr)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

        # 6. Failure during verification (bad public key)
        artifacts, before = self.make_previous_release_set()
        original_plist = self.info_plist.read_bytes()
        values = plistlib.loads(original_plist)
        values["SUPublicEDKey"] = TEST_WRONG_PUBLIC_KEY
        self.info_plist.write_bytes(plistlib.dumps(values))
        self.update_info(self.root / "dist/Kontext.app", SUPublicEDKey=TEST_WRONG_PUBLIC_KEY)
        result = self.run_script("build-release-artifacts.sh", env=base_env)
        self.info_plist.write_bytes(original_plist)
        self.install_dist_app()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SUPublicEDKey", result.stderr)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

        # 7. Failure during swap rolls back the previous release directory
        artifacts, before = self.make_previous_release_set()
        swap_bin = self.root / "swap-fail-bin"
        swap_bin.mkdir()
        self.write_executable(
            swap_bin / "mv",
            '''#!/bin/zsh
if [[ "$1" == *".release-staging."* && "$2" == *"/dist/release" ]]; then
  exit 1
fi
exec /bin/mv "$@"
''',
        )
        swap_env = dict(
            os.environ,
            PATH=str(swap_bin) + os.pathsep + str(fake_bin) + os.pathsep + os.environ["PATH"],
        )
        result = self.run_script("build-release-artifacts.sh", env=swap_env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("restored previous artifacts", result.stderr)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

        # 8. Success produces the complete 4-artifact set and cleans up staging
        artifacts, before = self.make_previous_release_set()
        result = self.run_script("build-release-artifacts.sh", env=base_env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(
            sorted(path.name for path in artifacts.iterdir()),
            sorted([self.dmg_name, "appcast.xml", "SHA256SUMS", "RELEASE_NOTES.md"]),
        )
        self.assertIn("New staged release notes.", (artifacts / "RELEASE_NOTES.md").read_text())
        self.assertNotEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

    def test_verify_release_artifacts_require_notes_flag_preserves_downloaded_mode(self):
        staged = self.root / "staged release"
        self.make_artifacts(staged)

        # Downloaded mode (no flag) still succeeds without RELEASE_NOTES.md
        result = self.run_script("verify-release-artifacts.sh", staged)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

        # Local-build staged verification (--require-release-notes) rejects missing notes
        result = self.run_script("verify-release-artifacts.sh", "--require-release-notes", staged)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Release notes are missing", result.stderr)

        # Rejects empty RELEASE_NOTES.md when required
        (staged / "RELEASE_NOTES.md").write_text("")
        result = self.run_script("verify-release-artifacts.sh", "--require-release-notes", staged)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Release notes are empty", result.stderr)

        # Passes when non-empty RELEASE_NOTES.md is present
        (staged / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        result = self.run_script("verify-release-artifacts.sh", "--require-release-notes", staged)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_next_version_continues_todays_sequence(self):
        shutil.copy2(REPOSITORY / "scripts/next-version.sh", self.scripts)
        git = ["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "t"], check=True)
        fake_bin = self.root / "bin"
        fake_bin.mkdir()
        self.write_executable(
            fake_bin / "date", '#!/bin/sh\n[ "$TZ" = Europe/Moscow ] && echo 26.11.2\n')
        env = dict(os.environ, PATH=str(fake_bin) + os.pathsep + os.environ["PATH"])

        def next_version():
            result = self.run_script("next-version.sh", env=env)
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout.strip()

        self.assertEqual(next_version(), "26.11.2.1")
        for tag in ("v1.5.0", "release-99", "v99.2.30.1", "99.12.31.1", "v26.11.1.4"):
            subprocess.run(git + ["tag", tag], check=True)
        self.assertEqual(next_version(), "26.11.2.1")
        subprocess.run(git + ["tag", "v26.11.2.9"], check=True)
        self.assertEqual(next_version(), "26.11.2.10")
        subprocess.run(git + ["tag", "v26.11.2.10"], check=True)
        self.assertEqual(next_version(), "26.11.2.11")
        subprocess.run(git + ["tag", "v26.11.22.7"], check=True)
        rejected = self.run_script("next-version.sh", env=env)
        self.assertNotEqual(rejected.returncode, 0)
        self.assertEqual(rejected.stdout.strip(), "")
        self.assertIn("v26.11.22.7", rejected.stderr)

    def test_release_version_must_strictly_increase_against_git_tags(self):
        git = ["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n',
            write_changelog=False,
        )
        subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "t"], check=True)
        env = dict(
            os.environ,
            PATH=str(fake_bin) + os.pathsep + os.environ["PATH"],
            BUILD_MARKER=str(build_marker),
        )

        def set_version(version, date):
            for plist_path in (self.info_plist, self.extension_info_plist):
                values = plistlib.loads(plist_path.read_bytes())
                values.update(CFBundleShortVersionString=version, CFBundleVersion=version)
                plist_path.write_bytes(plistlib.dumps(values))
            (self.root / "CHANGELOG.md").write_text(
                f"## {version} — {date}\n\nFixture notes.\n"
            )

        # No tags: passes and runs build.
        set_version("26.12.18.9", "2026-12-18")
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        # Unrelated / non-calendar tags and lower calendar tags are allowed.
        for tag in ("v1.5.0", "release-99", "v99.2.30.1", "v99.13.1.1", "99.12.31.1", "v26.12.18.8"):
            subprocess.run(git + ["tag", tag], check=True)
        build_marker.unlink()
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        # Equal tag blocks before swift build.
        subprocess.run(git + ["tag", "v26.12.18.9"], check=True)
        build_marker.unlink()
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("v26.12.18.9", result.stderr)
        self.assertIn("already exists", result.stderr)
        self.assertFalse(build_marker.exists())

        # Numeric 9 -> 10 comparison: 26.12.18.10 strictly exceeds v26.12.18.9.
        set_version("26.12.18.10", "2026-12-18")
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        # Lower version (9 vs existing 10, without tag 9) blocks before swift build.
        subprocess.run(git + ["tag", "-d", "v26.12.18.9"], check=True, capture_output=True)
        subprocess.run(git + ["tag", "v26.12.18.10"], check=True)
        set_version("26.12.18.9", "2026-12-18")
        build_marker.unlink()
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("v26.12.18.10", result.stderr)
        self.assertIn("strictly greater", result.stderr)
        self.assertFalse(build_marker.exists())

        # Future tag blocks a lower candidate before swift build.
        subprocess.run(git + ["tag", "v27.1.1.1"], check=True)
        set_version("26.12.18.11", "2026-12-18")
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("v27.1.1.1", result.stderr)
        self.assertIn("strictly greater", result.stderr)
        self.assertFalse(build_marker.exists())

    def test_build_release_artifacts_blocks_non_increasing_version_before_touching_artifacts(self):
        git = ["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "t"], check=True)
        self.write_executable(
            self.tools / "generate_appcast", "#!/bin/sh\necho unexpected >&2\nexit 99\n"
        )
        self.write_executable(
            self.scripts / "make-dmg.sh", "#!/bin/sh\necho unexpected >&2\nexit 99\n"
        )
        self.write_executable(
            self.scripts / "verify-release-artifacts.sh", "#!/bin/sh\nexit 0\n"
        )
        (self.root / "CHANGELOG.md").write_text(
            "## 26.11.22.1 — 2026-11-22\n\nFixture notes.\n"
        )
        artifacts = self.root / "dist/release"
        artifacts.mkdir(parents=True)
        sentinel = artifacts / "sentinel.txt"
        sentinel.write_text("keep me\n")

        for label, tag, expected_message in (
            ("equal", "v26.11.22.1", "already exists"),
            ("higher", "v26.11.22.2", "strictly greater"),
        ):
            with self.subTest(case=label):
                subprocess.run(git + ["tag", tag], check=True)
                result = self.run_script("build-release-artifacts.sh")
                subprocess.run(git + ["tag", "-d", tag], check=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(expected_message, result.stderr)
                self.assertEqual(sentinel.read_text(), "keep me\n")
                self.assertEqual(
                    sorted(path.name for path in artifacts.iterdir()), ["sentinel.txt"]
                )

    def test_already_tagged_release_still_allows_artifact_and_metadata_verification(self):
        git = ["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "t"], check=True)
        subprocess.run(git + ["tag", f"v{HOST_VERSION}"], check=True)
        (self.root / "CHANGELOG.md").write_text(
            f"## {HOST_VERSION} — 2026-11-22\n\nFixture notes.\n"
        )

        # Read-only metadata check on an already-tagged commit succeeds.
        metadata_check = subprocess.run(
            [
                "/bin/zsh", "-c",
                "source scripts/release-metadata.sh; "
                "require_calendar_version; "
                "require_matching_extension_version; "
                "extract_release_notes >/dev/null",
            ],
            cwd=self.root, text=True, capture_output=True, timeout=20,
        )
        self.assertEqual(metadata_check.returncode, 0, metadata_check.stdout + metadata_check.stderr)

        # Re-verifying existing release artifacts still succeeds in both modes.
        for mode, _, arguments in self.artifact_modes():
            with self.subTest(mode=mode):
                result = self.run_script("verify-release-artifacts.sh", *arguments)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_missing_signature_tool_blocks_verification(self):
        artifacts = self.root / "dist/release"
        self.make_artifacts(artifacts)
        (artifacts / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        (self.tools / "sign_update").unlink()
        result = self.run_script("verify-release-artifacts.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("sign_update", result.stderr)

    def test_downloaded_artifacts_are_verified_without_local_release_notes(self):
        downloaded = self.root / "downloaded release"
        self.make_artifacts(downloaded)
        result = self.run_script("verify-release-artifacts.sh", downloaded)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_signature_is_verified_against_the_trusted_public_key(self):
        downloaded = self.root / "downloaded"
        self.make_artifacts(downloaded)
        result = self.run_script("verify-release-artifacts.sh", downloaded)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

        values = plistlib.loads(self.info_plist.read_bytes())
        values["SUPublicEDKey"] = TEST_WRONG_PUBLIC_KEY
        self.info_plist.write_bytes(plistlib.dumps(values))
        result = self.run_script("verify-release-artifacts.sh", downloaded)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SUPublicEDKey", result.stderr)

    def test_missing_public_key_verifier_blocks_verification(self):
        downloaded = self.root / "downloaded"
        self.make_artifacts(downloaded)
        fake_bin = self.root / "bin"
        fake_bin.mkdir()
        os.symlink(sys.executable, fake_bin / "python3")
        result = self.run_script("verify-release-artifacts.sh", downloaded, env=dict(
            os.environ, PATH=str(fake_bin)))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("swift", result.stderr)

    def test_secret_scan_rejects_private_key_candidates_without_disclosing_them(self):
        for label, secret in (
            ("32-byte", base64.b64encode(bytes(range(32))).decode()),
            ("96-byte", base64.b64encode(bytes(range(96))).decode()),
            ("assigned-32-byte", "KEY=" + base64.b64encode(bytes(range(32))).decode()),
            ("assigned-96-byte", "KEY=" + base64.b64encode(bytes(range(96))).decode()),
        ):
            for location in ("appcast", "release-notes"):
                with self.subTest(label=label, location=location):
                    directory = self.root / f"downloaded-{label}-{location}"
                    self.make_artifacts(directory)
                    if location == "appcast":
                        appcast = directory / "appcast.xml"
                        appcast.write_text(
                            appcast.read_text() + f"<!-- {secret} -->\n"
                        )
                        self.write_checksums(directory)
                        artifact_name = "appcast.xml"
                    else:
                        (directory / "RELEASE_NOTES.md").write_text(
                            f"Fixture notes\n{secret}\n"
                        )
                        artifact_name = "RELEASE_NOTES.md"
                    result = self.run_script("verify-release-artifacts.sh", directory)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(artifact_name, result.stderr)
                    self.assertNotIn(secret.removeprefix("KEY="), result.stdout + result.stderr)

    def test_secret_scan_allows_public_key_and_checksums(self):
        downloaded = self.root / "downloaded"
        self.make_artifacts(downloaded)
        (downloaded / "RELEASE_NOTES.md").write_text(
            f"Fixture notes\nSUPublicEDKey: {TEST_PUBLIC_KEY}\n"
        )
        result = self.run_script("verify-release-artifacts.sh", downloaded)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_invalid_downloaded_signature_is_rejected(self):
        downloaded = self.root / "downloaded"
        self.make_artifacts(downloaded, signature="invalid-signature")
        result = self.run_script("verify-release-artifacts.sh", downloaded)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("signature", result.stderr)

    def test_default_verification_still_requires_local_notes(self):
        artifacts = self.root / "dist/release"
        self.make_artifacts(artifacts)
        notes = artifacts / "RELEASE_NOTES.md"
        notes.write_text("Fixture notes\n")
        result = self.run_script("verify-release-artifacts.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        notes.unlink()
        result = self.run_script("verify-release-artifacts.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Release notes", result.stderr)

    def test_bundle_static_checks_accept_valid_fixture(self):
        app = self.new_bundle()
        result = self.run_static_smoke(app)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Static checks passed", result.stdout)

    def test_bundle_rejects_missing_and_unexpected_resources(self):
        cases = (
            ("host-missing-icon", "Contents/Resources/Kontext.icns", None,
             "Host Contents/Resources"),
            ("host-missing-localization", "Contents/Resources/en.lproj", None,
             "Host Contents/Resources"),
            ("host-extra", None, "Contents/Resources/Extra.txt",
             "Host Contents/Resources"),
            ("host-extra-localization", None, "Contents/Resources/de.lproj",
             "Host Contents/Resources"),
            ("extension-missing", "Contents/PlugIns/KontextFinderSync.appex/Contents/Resources/en.lproj",
             None, "FinderSync Contents/Resources"),
            ("extension-extra", None,
             "Contents/PlugIns/KontextFinderSync.appex/Contents/Resources/Extra.txt",
             "FinderSync Contents/Resources"),
        )
        for index, (name, remove, add, message) in enumerate(cases):
            with self.subTest(case=name):
                app = self.new_bundle(f"resources-{index}")
                if remove:
                    target = app / remove
                    if target.is_dir():
                        shutil.rmtree(target)
                    else:
                        target.unlink()
                if add:
                    target = app / add
                    if add.endswith(".lproj"):
                        target.mkdir()
                    else:
                        target.write_text("extra\n")
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_bundle_rejects_empty_localization_files(self):
        app = self.new_bundle("empty-localization")
        for relative, original in (
            ("Contents/Resources/ru.lproj/Localizable.strings", LOCALIZATION_TABLES[("host", "ru")]),
            (
                "Contents/PlugIns/KontextFinderSync.appex/Contents/Resources/en.lproj/Localizable.strings",
                LOCALIZATION_TABLES[("extension", "en")],
            ),
        ):
            with self.subTest(path=relative):
                path = app / relative
                path.write_text("")
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Localizable.strings", result.stderr)
                path.write_text(original)
                self.sign(app)

    def test_package_app_copies_only_localizable_strings_from_lproj(self):
        (self.root / "Sources/Kontext/Resources/Kontext.icns").write_bytes(b"fixture icon\n")
        (self.root / "Sources/Kontext/Resources/ru.lproj/.DS_Store").write_bytes(b"stray")
        (self.root / "Sources/Kontext/Resources/en.lproj/Localizable.strings~").write_text("backup\n")
        (self.root / "Sources/KontextFinderSync/Resources/ru.lproj/notes.txt").write_text("stray\n")
        nested = self.root / "Sources/KontextFinderSync/Resources/en.lproj/extra"
        nested.mkdir()
        (nested / "stray.txt").write_text("stray\n")

        fake_bin_path = self.root / "fake-build-bin"
        fake_bin_path.mkdir()
        shutil.copyfile(self.stub_binaries["host"], fake_bin_path / "Kontext")
        (fake_bin_path / "Kontext").chmod(0o755)
        shutil.copyfile(self.stub_binaries["appex"], fake_bin_path / "KontextFinderSync")
        (fake_bin_path / "KontextFinderSync").chmod(0o755)

        framework = fake_bin_path / "Sparkle.framework"
        (framework / "Versions/B/Resources").mkdir(parents=True)
        self.add_sparkle_xpc_helpers(framework)
        shutil.copyfile(self.stub_binaries["arm64"], framework / "Versions/B/Sparkle")
        (framework / "Versions/B/Sparkle").chmod(0o755)
        shutil.copyfile(self.stub_binaries["arm64"], framework / "Versions/B/Autoupdate")
        (framework / "Versions/B/Autoupdate").chmod(0o755)
        (framework / "Versions/B/Resources/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "fixture.Sparkle",
            "CFBundleExecutable": "Sparkle",
            "CFBundlePackageType": "FMWK",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        }))
        (framework / "Versions/Current").symlink_to("B")
        (framework / "Sparkle").symlink_to("Versions/Current/Sparkle")
        (framework / "Resources").symlink_to("Versions/Current/Resources")
        (framework / "Autoupdate").symlink_to("Versions/Current/Autoupdate")

        fake_bin = self.root / "fake-swift-bin"
        fake_bin.mkdir()
        self.write_executable(
            fake_bin / "swift",
            "#!/bin/sh\n"
            'for arg in "$@"; do\n'
            '  if [ "$arg" = "--show-bin-path" ]; then\n'
            f'    printf "%s\\n" "{fake_bin_path}"\n'
            "    exit 0\n"
            "  fi\n"
            "done\n"
            "exit 0\n",
        )

        env = dict(os.environ, PATH=str(fake_bin) + os.pathsep + os.environ["PATH"])
        result = self.run_script("package-app.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

        packaged_app = self.root / "dist/Kontext.app"
        for lproj, expected in (
            (packaged_app / "Contents/Resources/ru.lproj", LOCALIZATION_TABLES[("host", "ru")]),
            (packaged_app / "Contents/Resources/en.lproj", LOCALIZATION_TABLES[("host", "en")]),
            (
                packaged_app / "Contents/PlugIns/KontextFinderSync.appex/Contents/Resources/ru.lproj",
                LOCALIZATION_TABLES[("extension", "ru")],
            ),
            (
                packaged_app / "Contents/PlugIns/KontextFinderSync.appex/Contents/Resources/en.lproj",
                LOCALIZATION_TABLES[("extension", "en")],
            ),
        ):
            with self.subTest(lproj=str(lproj.relative_to(packaged_app))):
                self.assertEqual([entry.name for entry in lproj.iterdir()], ["Localizable.strings"])
                strings = lproj / "Localizable.strings"
                self.assertFalse(strings.is_symlink())
                self.assertEqual(strings.read_text(), expected)

    def test_bundle_rejects_extra_files_inside_lproj(self):
        cases = (
            ("host-dotfile", "Contents/Resources/ru.lproj/.DS_Store", False, "Host ru.lproj"),
            ("host-extra-file", "Contents/Resources/en.lproj/Extra.strings", False, "Host en.lproj"),
            (
                "extension-extra-file",
                "Contents/PlugIns/KontextFinderSync.appex/Contents/Resources/ru.lproj/notes.txt",
                False,
                "FinderSync ru.lproj",
            ),
            (
                "extension-extra-dir",
                "Contents/PlugIns/KontextFinderSync.appex/Contents/Resources/en.lproj/subdir",
                True,
                "FinderSync en.lproj",
            ),
        )
        for name, relative, is_dir, label in cases:
            with self.subTest(case=name):
                app = self.new_bundle(f"lproj-extra-{name}")
                extra = app / relative
                if is_dir:
                    extra.mkdir()
                else:
                    extra.write_text("stray\n")
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(label, result.stderr)
                self.assertIn("must contain exactly [Localizable.strings]", result.stderr)

    def test_bundle_rejects_symlinked_localization_files(self):
        cases = (
            (
                "host-strings-symlink",
                "Contents/Resources/en.lproj/Localizable.strings",
                "../ru.lproj/Localizable.strings",
                "regular file, not a symlink",
            ),
            (
                "extension-strings-symlink",
                "Contents/PlugIns/KontextFinderSync.appex/Contents/Resources/ru.lproj/Localizable.strings",
                "../en.lproj/Localizable.strings",
                "regular file, not a symlink",
            ),
            (
                "host-lproj-symlink",
                "Contents/Resources/en.lproj",
                "ru.lproj",
                "not a directory",
            ),
        )
        for name, relative, target, message in cases:
            with self.subTest(case=name):
                app = self.new_bundle(f"lproj-symlink-{name}")
                path = app / relative
                if path.is_dir():
                    shutil.rmtree(path)
                else:
                    path.unlink()
                path.symlink_to(target)
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_bundle_rejects_syntax_broken_localization_files(self):
        cases = (
            ("host-ru", "Contents/Resources/ru.lproj/Localizable.strings", "Host ru.lproj"),
            (
                "extension-en",
                "Contents/PlugIns/KontextFinderSync.appex/Contents/Resources/en.lproj/Localizable.strings",
                "FinderSync en.lproj",
            ),
        )
        for name, relative, label in cases:
            with self.subTest(case=name):
                app = self.new_bundle(f"lproj-syntax-{name}")
                (app / relative).write_text('"broken" = "unterminated\n')
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(label, result.stderr)
                self.assertIn("failed syntax check", result.stderr)

    def test_bundle_rejects_swapped_localization_tables(self):
        cases = (
            (
                "host-ru-en-swapped",
                "Contents/Resources/ru.lproj/Localizable.strings",
                LOCALIZATION_TABLES[("host", "en")],
                "Host ru.lproj",
            ),
            (
                "extension-ru-en-swapped",
                "Contents/PlugIns/KontextFinderSync.appex/Contents/Resources/en.lproj/Localizable.strings",
                LOCALIZATION_TABLES[("extension", "ru")],
                "FinderSync en.lproj",
            ),
            (
                "host-given-extension-table",
                "Contents/Resources/en.lproj/Localizable.strings",
                LOCALIZATION_TABLES[("extension", "en")],
                "Host en.lproj",
            ),
            (
                "extension-given-host-table",
                "Contents/PlugIns/KontextFinderSync.appex/Contents/Resources/ru.lproj/Localizable.strings",
                LOCALIZATION_TABLES[("host", "ru")],
                "FinderSync ru.lproj",
            ),
        )
        for name, relative, content, label in cases:
            with self.subTest(case=name):
                app = self.new_bundle(f"lproj-swapped-{name}")
                (app / relative).write_text(content)
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(label, result.stderr)
                self.assertIn("does not match source table", result.stderr)

    def test_bundle_rejects_private_files_and_sparkle_headers(self):
        private_paths = (
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/.claude/skills/release/SKILL.md",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/.agents/skills/release/SKILL.md",
        )
        for index, relative in enumerate(private_paths):
            with self.subTest(private=relative):
                app = self.new_bundle(f"private-{index}")
                injected = app / relative
                injected.parent.mkdir(parents=True)
                injected.write_text("private\n")
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("private file", result.stderr)
                self.assertIn(".claude" if ".claude" in relative else ".agents", result.stderr)
        with self.subTest(header=True):
            app = self.new_bundle("header")
            header = app / "Contents/Frameworks/Sparkle.framework/Versions/B/Headers/Sparkle.h"
            header.parent.mkdir(parents=True)
            header.write_text("// fixture header\n")
            self.sign(app)
            result = self.run_static_smoke(app)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Sparkle header", result.stderr)
            self.assertIn("Headers", result.stderr)
        with self.subTest(modulemap=True):
            app = self.new_bundle("modulemap")
            modulemap = app / "Contents/Frameworks/Sparkle.framework/Versions/B/Modules/module.modulemap"
            modulemap.parent.mkdir(parents=True)
            modulemap.write_text("module fixture {}\n")
            self.sign(app)
            result = self.run_static_smoke(app)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Sparkle header", result.stderr)
        with self.subTest(swiftpm_bundle=True):
            app = self.new_bundle("swiftpm-bundle")
            bundle_dir = (
                app / "Contents/Frameworks/Sparkle.framework/Versions/B/Resources"
                / "Kontext_Kontext.bundle"
            )
            bundle_dir.mkdir(parents=True)
            (bundle_dir / "Info.plist").write_text("fixture\n")
            self.sign(app)
            result = self.run_static_smoke(app)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("SwiftPM resource bundle", result.stderr)
            self.assertIn("Kontext_Kontext.bundle", result.stderr)

    def test_bundle_rejects_non_arm64_binaries(self):
        for name, relative in (
            ("main", "Contents/MacOS/Kontext"),
            ("nested", "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"),
            ("appex", "Contents/PlugIns/KontextFinderSync.appex/Contents/MacOS/KontextFinderSync"),
        ):
            with self.subTest(binary=name):
                app = self.new_bundle(f"architecture-{name}")
                binary = app / relative
                shutil.copyfile(self.stub_binaries["x86_64"], binary)
                binary.chmod(0o755)
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("arm64", result.stderr)
                self.assertIn("x86_64", result.stderr)

    def test_bundle_rejects_nested_lipo_failures_and_non_exact_arm64(self):
        app = self.new_bundle("nested-lipo")
        fake_bin = self.root / "fake-lipo-bin"
        fake_bin.mkdir()
        self.write_executable(fake_bin / "lipo", '''#!/bin/sh
if [ "$1" = "-archs" ]; then
  case "$2" in
    */Versions/B/Sparkle)
      case "$FAKE_LIPO_MODE" in
        empty) exit 0 ;;
        error) exit 1 ;;
        *) printf '%s\\n' "$FAKE_LIPO_MODE"; exit 0 ;;
      esac
      ;;
  esac
fi
exec /usr/bin/lipo "$@"
''')
        base_env = dict(
            os.environ,
            KONTEXT_SMOKE_STATIC_ONLY="1",
            PATH=str(fake_bin) + os.pathsep + os.environ["PATH"],
        )
        for mode, expected in (
            ("empty", "empty architecture list"),
            ("error", "Could not inspect Mach-O architectures"),
            ("arm64e", "arm64e"),
            ("x86_64", "x86_64"),
            ("arm64 x86_64", "arm64 x86_64"),
        ):
            with self.subTest(mode=mode):
                result = self.run_script(
                    "smoke-test-app.sh", app,
                    env=dict(base_env, FAKE_LIPO_MODE=mode),
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                self.assertIn(expected, result.stderr)

        with self.subTest(mode="arm64"):
            result = self.run_script(
                "smoke-test-app.sh", app,
                env=dict(base_env, FAKE_LIPO_MODE="arm64"),
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("Static checks passed", result.stdout)

    def test_bundle_rejects_special_files_and_unreadable_entries(self):
        with self.subTest(case="fifo"):
            app = self.new_bundle("fifo-bundle")
            fifo_path = app / "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/pipe.fifo"
            os.mkfifo(fifo_path)
            started = time.monotonic()
            result = self.run_static_smoke(app)
            elapsed = time.monotonic() - started
            self.assertNotEqual(result.returncode, 0)
            self.assertLess(elapsed, 5.0)
            self.assertIn("special file", result.stderr)

        with self.subTest(case="unreadable-file"):
            app = self.new_bundle("unreadable-file")
            secret_file = app / "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/locked.dat"
            secret_file.write_bytes(b"data")
            secret_file.chmod(0o000)
            self.addCleanup(secret_file.chmod, 0o644)
            result = self.run_static_smoke(app)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Could not read bundle file header", result.stderr)

        with self.subTest(case="unreadable-dir"):
            app = self.new_bundle("unreadable-dir")
            locked_dir = app / "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/locked"
            locked_dir.mkdir()
            (locked_dir / "hidden.bin").write_bytes(b"data")
            locked_dir.chmod(0o000)
            self.addCleanup(locked_dir.chmod, 0o755)
            result = self.run_static_smoke(app)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Could not traverse bundle directory", result.stderr)

    def prepare_package_fixture(self, universal_sparkle=False):
        host_resources = self.root / "Sources/Kontext/Resources"
        (host_resources / "Kontext.icns").write_bytes(b"fixture icon\n")
        for language in ("ru", "en"):
            lang_dir = host_resources / f"{language}.lproj"
            lang_dir.mkdir(exist_ok=True)
            (lang_dir / "Localizable.strings").write_text('"key" = "value";\n')

        ext_resources = self.root / "Sources/KontextFinderSync/Resources"
        for language in ("ru", "en"):
            lang_dir = ext_resources / f"{language}.lproj"
            lang_dir.mkdir(exist_ok=True)
            (lang_dir / "Localizable.strings").write_text('"key" = "value";\n')

        bin_dir = self.root / "fake-release-bin"
        if bin_dir.exists():
            shutil.rmtree(bin_dir)
        bin_dir.mkdir()
        shutil.copyfile(self.stub_binaries["host"], bin_dir / "Kontext")
        (bin_dir / "Kontext").chmod(0o755)
        shutil.copyfile(self.stub_binaries["appex"], bin_dir / "KontextFinderSync")
        (bin_dir / "KontextFinderSync").chmod(0o755)

        framework = bin_dir / "Sparkle.framework"
        (framework / "Versions/B/Resources").mkdir(parents=True)
        self.add_sparkle_xpc_helpers(framework)
        sparkle_bin = framework / "Versions/B/Sparkle"
        if universal_sparkle:
            subprocess.run(
                [
                    "lipo", "-create",
                    str(self.stub_binaries["arm64"]),
                    str(self.stub_binaries["x86_64"]),
                    "-output", str(sparkle_bin),
                ],
                check=True, capture_output=True, timeout=10,
            )
        else:
            shutil.copyfile(self.stub_binaries["arm64"], sparkle_bin)
        sparkle_bin.chmod(0o755)
        autoupdate = framework / "Versions/B/Autoupdate"
        shutil.copyfile(self.stub_binaries["arm64"], autoupdate)
        autoupdate.chmod(0o755)
        (framework / "Versions/Current").symlink_to("B")
        (framework / "Sparkle").symlink_to("Versions/Current/Sparkle")
        (framework / "Resources").symlink_to("Versions/Current/Resources")
        (framework / "Autoupdate").symlink_to("Versions/Current/Autoupdate")
        (framework / "Versions/B/Resources/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "fixture.Sparkle",
            "CFBundleExecutable": "Sparkle",
            "CFBundlePackageType": "FMWK",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        }))

        fake_bin = self.root / "fake-package-bin"
        fake_bin.mkdir(exist_ok=True)
        self.write_executable(fake_bin / "swift", f'''#!/bin/sh
for arg in "$@"; do
  if [ "$arg" = "--show-bin-path" ]; then
    printf '%s\\n' '{bin_dir}'
    exit 0
  fi
done
exit 0
''')
        return bin_dir, framework, fake_bin

    def test_package_app_fails_closed_on_sparkle_macho_and_special_files(self):
        _, framework, fake_bin = self.prepare_package_fixture(universal_sparkle=True)
        env = dict(os.environ, PATH=str(fake_bin) + os.pathsep + os.environ["PATH"])

        with self.subTest(case="universal-sparkle-thinned-cleanly"):
            result = self.run_script("package-app.sh", env=env)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("Packaged ", result.stdout)

        with self.subTest(case="fifo-in-sparkle"):
            fifo_path = framework / "Versions/B/Resources/pipe.fifo"
            os.mkfifo(fifo_path)
            try:
                started = time.monotonic()
                result = self.run_script("package-app.sh", env=env)
                elapsed = time.monotonic() - started
                self.assertNotEqual(result.returncode, 0)
                self.assertLess(elapsed, 5.0)
                self.assertIn("special file", result.stderr)
            finally:
                fifo_path.unlink(missing_ok=True)

        self.write_executable(fake_bin / "lipo", '''#!/bin/sh
if [ "$1" = "-archs" ]; then
  case "$2" in
    */Versions/B/Sparkle)
      case "$FAKE_LIPO_MODE" in
        empty) exit 0 ;;
        error) exit 1 ;;
        *) printf '%s\\n' "$FAKE_LIPO_MODE"; exit 0 ;;
      esac
      ;;
  esac
fi
exec /usr/bin/lipo "$@"
''')
        for mode, expected in (
            ("empty", "empty architecture list"),
            ("error", "Could not inspect Mach-O architectures"),
            ("arm64e", "arm64e"),
            ("x86_64", "x86_64"),
            ("arm64e x86_64", "No arm64 slice"),
        ):
            with self.subTest(lipo_mode=mode):
                result = self.run_script(
                    "package-app.sh",
                    env=dict(env, FAKE_LIPO_MODE=mode),
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(expected, result.stderr)

    def test_bundle_rejects_broken_or_unsafe_symlinks(self):
        outside = self.root / "outside-target"
        outside.write_text("outside\n")
        for name, target, message in (
            ("broken", "Missing", "broken"),
            ("absolute", "/tmp", "relative"),
            ("escaping", "../../../../../outside-target", "escapes"),
        ):
            with self.subTest(symlink=name):
                app = self.new_bundle(f"symlink-{name}")
                link = app / "Contents/Frameworks/Sparkle.framework/Resources"
                link.unlink()
                link.symlink_to(target)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("symlink", result.stderr)
                self.assertIn(message, result.stderr)

    def test_bundle_rejects_invalid_signature(self):
        app = self.new_bundle("bad-signature")
        icon = app / "Contents/Resources/Kontext.icns"
        icon.write_bytes(icon.read_bytes() + b"tampered")
        result = self.run_static_smoke(app)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("Static checks passed", result.stdout)

    def test_bundle_rejects_mutated_sparkle_fields(self):
        cases = (
            ("feed-insecure", {"SUFeedURL": "http://insecure.invalid/appcast.xml"},
             ("SUFeedURL", "HTTPS")),
            ("feed-mismatch", {"SUFeedURL": "https://other.invalid/appcast.xml"},
             ("SUFeedURL", "does not match")),
            ("key-short", {"SUPublicEDKey": "fixture-public-key"},
             ("SUPublicEDKey", "32-byte", "base64")),
            ("key-invalid-base64", {"SUPublicEDKey": "!" * 43 + "="},
             ("SUPublicEDKey", "32-byte")),
            ("key-wrong-length", {"SUPublicEDKey": base64.b64encode(bytes(31)).decode()},
             ("SUPublicEDKey", "32-byte")),
            ("key-mismatch", {"SUPublicEDKey": base64.b64encode(b"\x01" * 32).decode()},
             ("SUPublicEDKey", "does not match")),
            ("automatic-checks", {"SUEnableAutomaticChecks": False},
             ("SUEnableAutomaticChecks", "true")),
            ("automatic-update", {"SUAutomaticallyUpdate": True},
             ("SUAutomaticallyUpdate", "false")),
            ("check-interval", {"SUScheduledCheckInterval": 60},
             ("SUScheduledCheckInterval", "does not match")),
            ("check-interval-zero", {"SUScheduledCheckInterval": 0},
             ("SUScheduledCheckInterval", "positive integer")),
            ("check-interval-bool", {"SUScheduledCheckInterval": True},
             ("SUScheduledCheckInterval", "integer", "bool")),
            ("automatic-checks-string", {"SUEnableAutomaticChecks": "true"},
             ("SUEnableAutomaticChecks", "boolean", "str")),
            ("automatic-update-string", {"SUAutomaticallyUpdate": "false"},
             ("SUAutomaticallyUpdate", "boolean", "str")),
        )
        for name, changes, messages in cases:
            with self.subTest(field=name):
                app = self.new_bundle(f"sparkle-{name}")
                self.update_info(app, **changes)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                for message in messages:
                    self.assertIn(message, result.stderr)

    def test_bundle_rejects_simultaneous_source_and_packaged_update_contract_drift(self):
        cases = (
            (
                "foreign-feed",
                {"SUFeedURL": "https://other.invalid/appcast.xml"},
                ("SUFeedURL", "canonical feed URL"),
            ),
            (
                "short-interval",
                {"SUScheduledCheckInterval": 60},
                ("SUScheduledCheckInterval", "86400"),
            ),
            (
                "bool-interval",
                {"SUScheduledCheckInterval": True},
                ("SUScheduledCheckInterval", "integer", "bool"),
            ),
        )
        original_source = self.info_plist.read_bytes()
        for name, changes, messages in cases:
            with self.subTest(case=name):
                self.info_plist.write_bytes(original_source)
                source_values = plistlib.loads(original_source)
                source_values.update(changes)
                self.info_plist.write_bytes(plistlib.dumps(source_values))
                app = self.new_bundle(f"simultaneous-{name}")
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                for message in messages:
                    self.assertIn(message, result.stderr)
        self.info_plist.write_bytes(original_source)

    def test_bundle_rejects_missing_url_scheme_and_bad_host_fields(self):
        cases = (
            (
                "url-scheme",
                {"CFBundleURLTypes": [{
                    "CFBundleURLName": "dev.gotacat.Kontext.url",
                    "CFBundleURLSchemes": ["other"],
                }]},
                ("CFBundleURLTypes", "kontext"),
            ),
            ("bundle-id", {"CFBundleIdentifier": "dev.gotacat.Other"},
             ("CFBundleIdentifier",)),
            ("display-name", {"CFBundleDisplayName": "Other"},
             ("CFBundleDisplayName",)),
            ("executable", {"CFBundleExecutable": "OtherExecutable"},
             ("CFBundleExecutable", "Kontext")),
            ("package-type", {"CFBundlePackageType": "BNDL"},
             ("CFBundlePackageType", "APPL")),
            ("ui-element", {"LSUIElement": False},
             ("LSUIElement", "true")),
            ("ui-element-string", {"LSUIElement": "true"},
             ("LSUIElement", "boolean", "str")),
            ("minimum-system", {"LSMinimumSystemVersion": "15.0"},
             ("LSMinimumSystemVersion", "26.0")),
            ("icon", {"CFBundleIconFile": "Other.icns"},
             ("CFBundleIconFile", "Kontext.icns")),
            ("host-version", {"CFBundleVersion": "26.11.22.2"},
             ("Host CFBundleVersion", "does not match")),
            ("host-version-int", {"CFBundleVersion": 26},
             ("CFBundleVersion", "string", "int")),
            ("host-short-version", {"CFBundleShortVersionString": "26.11.21.1"},
             ("Host CFBundleShortVersionString", "does not match")),
            ("host-short-version-int", {"CFBundleShortVersionString": 26},
             ("CFBundleShortVersionString", "string", "int")),
        )
        for name, changes, messages in cases:
            with self.subTest(field=name):
                app = self.new_bundle(f"host-{name}")
                self.update_info(app, **changes)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                for message in messages:
                    self.assertIn(message, result.stderr)

    def test_bundle_rejects_extension_version_mismatch(self):
        cases = (
            ("short", {"CFBundleShortVersionString": "26.11.21.1"},
             ("FinderSync CFBundleShortVersionString", "does not match host")),
            ("build", {"CFBundleVersion": "26.11.22.2"},
             ("FinderSync CFBundleVersion", "does not match host")),
        )
        for name, changes, messages in cases:
            with self.subTest(case=name):
                app = self.new_bundle(f"extension-version-{name}")
                self.update_extension_info(app, **changes)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                for message in messages:
                    self.assertIn(message, result.stderr)

    def test_bundle_rejects_mutated_extension_plist_fields(self):
        cases = (
            ("bundle-id", {"CFBundleIdentifier": "dev.gotacat.Kontext.Other"},
             ("CFBundleIdentifier",)),
            ("executable", {"CFBundleExecutable": "OtherFinderSync"},
             ("CFBundleExecutable", "KontextFinderSync")),
            ("package-type", {"CFBundlePackageType": "APPL"},
             ("CFBundlePackageType", "XPC!")),
            ("extension-point", {"NSExtension": {
                "NSExtensionPointIdentifier": "com.apple.Other",
                "NSExtensionPrincipalClass": "KontextFinderSync",
            }}, ("NSExtensionPointIdentifier", "com.apple.FinderSync")),
            ("principal-class", {"NSExtension": {
                "NSExtensionPointIdentifier": "com.apple.FinderSync",
                "NSExtensionPrincipalClass": "OtherClass",
            }}, ("NSExtensionPrincipalClass", "KontextFinderSync")),
            ("minimum-system", {"LSMinimumSystemVersion": "15.0"},
             ("LSMinimumSystemVersion", "26.0")),
            ("version-int", {"CFBundleVersion": 26},
             ("CFBundleVersion", "string", "int")),
            ("short-version-int", {"CFBundleShortVersionString": 26},
             ("CFBundleShortVersionString", "string", "int")),
        )
        for name, changes, messages in cases:
            with self.subTest(field=name):
                app = self.new_bundle(f"extension-{name}")
                self.update_extension_info(app, **changes)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                for message in messages:
                    self.assertIn(message, result.stderr)

    def test_bundle_rejects_missing_extension_main_symbol(self):
        app = self.new_bundle("missing-extension-main")
        executable = app / "Contents/PlugIns/KontextFinderSync.appex/Contents/MacOS/KontextFinderSync"
        shutil.copyfile(self.stub_binaries["arm64"], executable)
        executable.chmod(0o755)
        self.sign(app)
        result = self.run_static_smoke(app)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("Static checks passed", result.stdout)
        self.assertIn("_NSExtensionMain", result.stderr)

    def test_bundle_rejects_host_missing_rpath_or_sparkle_linkage(self):
        cases = (
            ("missing-rpath", "host-no-rpath", ("LC_RPATH", "@executable_path/../Frameworks")),
            ("missing-sparkle", "host-no-sparkle", ("Sparkle.framework",)),
        )
        for name, binary_key, messages in cases:
            with self.subTest(case=name):
                app = self.new_bundle(f"host-linkage-{name}")
                host_exec = app / "Contents/MacOS/Kontext"
                shutil.copyfile(self.stub_binaries[binary_key], host_exec)
                host_exec.chmod(0o755)
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                for message in messages:
                    self.assertIn(message, result.stderr)

    def test_bundle_enforces_extension_linkage_rpath_and_symbol_isolation(self):
        with self.subTest(case="system-rpath-allowed"):
            app = self.new_bundle("appex-system-rpath")
            executable = app / "Contents/PlugIns/KontextFinderSync.appex/Contents/MacOS/KontextFinderSync"
            shutil.copyfile(self.stub_binaries["appex-with-system-rpath"], executable)
            executable.chmod(0o755)
            self.sign(app)
            result = self.run_static_smoke(app)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("Static checks passed", result.stdout)

        cases = (
            ("links-sparkle", "appex-with-sparkle", ("FinderSync", "Sparkle.framework")),
            ("forbidden-rpath", "appex-with-rpath", ("forbidden rpath", "@executable_path/../Frameworks")),
            ("applescript-symbol", "appex-with-applescript", ("NSAppleScript",)),
        )
        for name, binary_key, messages in cases:
            with self.subTest(case=name):
                app = self.new_bundle(f"appex-isolation-{name}")
                executable = app / "Contents/PlugIns/KontextFinderSync.appex/Contents/MacOS/KontextFinderSync"
                shutil.copyfile(self.stub_binaries[binary_key], executable)
                executable.chmod(0o755)
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                for message in messages:
                    self.assertIn(message, result.stderr)

    def test_bundle_fails_closed_when_otool_or_nm_fails(self):
        app = self.new_bundle("tool-failure")
        for tool in ("otool", "nm"):
            with self.subTest(tool=tool):
                fake_bin = self.root / f"failing-{tool}-bin"
                fake_bin.mkdir()
                self.write_executable(
                    fake_bin / tool,
                    f"#!/bin/sh\necho 'simulated {tool} error' >&2\nexit 1\n",
                )
                env = dict(
                    os.environ,
                    PATH=str(fake_bin) + os.pathsep + os.environ["PATH"],
                )
                result = self.run_static_smoke(app, env=env)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                self.assertIn("Could not inspect", result.stderr)

    def test_bundle_rejects_sparkle_xpc_helper_without_runtime_flag(self):
        for xpc_name in ("Downloader.xpc", "Installer.xpc"):
            with self.subTest(helper=xpc_name):
                app = self.new_bundle(f"xpc-no-runtime-{xpc_name}")
                framework = app / "Contents/Frameworks/Sparkle.framework"
                xpc = framework / "Versions/B/XPCServices" / xpc_name
                self.run_codesign("--force", "--sign", "-", "--timestamp=none", xpc)
                self.run_codesign("--force", "--sign", "-", "--timestamp=none", framework)
                self.run_codesign("--force", "--sign", "-", "--timestamp=none", app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                self.assertIn("hardened runtime", result.stderr)
                self.assertIn(xpc_name, result.stderr)

        with self.subTest(case="missing-xpc-helper"):
            app = self.new_bundle("xpc-missing")
            framework = app / "Contents/Frameworks/Sparkle.framework"
            shutil.rmtree(framework / "Versions/B/XPCServices/Downloader.xpc")
            self.run_codesign("--force", "--sign", "-", "--timestamp=none", framework)
            self.run_codesign("--force", "--sign", "-", "--timestamp=none", app)
            result = self.run_static_smoke(app)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("Static checks passed", result.stdout)
            self.assertIn("Sparkle XPC helper is missing", result.stderr)
            self.assertIn("Downloader.xpc", result.stderr)

    def test_bundle_rejects_missing_or_incomplete_entitlements(self):
        with self.subTest(case="missing-entitlements"):
            app = self.new_bundle("entitlements-missing")
            appex = app / "Contents/PlugIns/KontextFinderSync.appex"
            self.run_codesign("--force", "--sign", "-", "--timestamp=none", appex)
            self.run_codesign("--force", "--sign", "-", "--timestamp=none", app)
            result = self.run_static_smoke(app)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("Static checks passed", result.stdout)
            self.assertIn("entitlements", result.stderr)

        variants = (
            (
                "sandbox-disabled",
                {
                    "com.apple.security.app-sandbox": False,
                    "com.apple.security.temporary-exception.files.home-relative-path.read-only": [
                        "/Library/Application Support/Kontext/",
                    ],
                },
                ("com.apple.security.app-sandbox",),
            ),
            (
                "sandbox-missing",
                {
                    "com.apple.security.temporary-exception.files.home-relative-path.read-only": [
                        "/Library/Application Support/Kontext/",
                    ],
                },
                ("com.apple.security.app-sandbox",),
            ),
            (
                "exception-missing",
                {
                    "com.apple.security.app-sandbox": True,
                    "com.apple.security.temporary-exception.files.home-relative-path.read-only": [
                        "/Library/Other/",
                    ],
                },
                (
                    "temporary-exception.files.home-relative-path.read-only",
                    "/Library/Application Support/Kontext/",
                ),
            ),
            (
                "exception-without-trailing-slash",
                {
                    "com.apple.security.app-sandbox": True,
                    "com.apple.security.temporary-exception.files.home-relative-path.read-only": [
                        "/Library/Application Support/Kontext",
                    ],
                },
                ("temporary-exception", "/Library/Application Support/Kontext/"),
            ),
        )
        for name, entitlements, messages in variants:
            with self.subTest(case=name):
                app = self.new_bundle(f"entitlements-{name}")
                path = self.root / f"entitlements-{name}.plist"
                path.write_bytes(plistlib.dumps(entitlements))
                self.sign_appex(app, entitlements_path=path)
                self.run_codesign("--force", "--sign", "-", "--timestamp=none", app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                for message in messages:
                    self.assertIn(message, result.stderr)

    def test_bundle_rejects_extra_or_mistyped_entitlements(self):
        variants = (
            (
                "second-read-only-path",
                {
                    "com.apple.security.app-sandbox": True,
                    "com.apple.security.temporary-exception.files.home-relative-path.read-only": [
                        "/Library/Application Support/Kontext/",
                        "/Library/Preferences/",
                    ],
                },
                (
                    "entitlements",
                    "temporary-exception.files.home-relative-path.read-only",
                    "single-item string array",
                ),
            ),
            (
                "read-write-entitlement",
                {
                    "com.apple.security.app-sandbox": True,
                    "com.apple.security.temporary-exception.files.home-relative-path.read-only": [
                        "/Library/Application Support/Kontext/",
                    ],
                    "com.apple.security.temporary-exception.files.home-relative-path.read-write": [
                        "/Library/Application Support/Kontext/",
                    ],
                },
                (
                    "entitlements",
                    "unexpected keys",
                    "com.apple.security.temporary-exception.files.home-relative-path.read-write",
                ),
            ),
            (
                "network-client-entitlement",
                {
                    "com.apple.security.app-sandbox": True,
                    "com.apple.security.temporary-exception.files.home-relative-path.read-only": [
                        "/Library/Application Support/Kontext/",
                    ],
                    "com.apple.security.network.client": True,
                },
                (
                    "entitlements",
                    "unexpected keys",
                    "com.apple.security.network.client",
                ),
            ),
            (
                "exception-wrong-type-string",
                {
                    "com.apple.security.app-sandbox": True,
                    "com.apple.security.temporary-exception.files.home-relative-path.read-only": (
                        "/Library/Application Support/Kontext/"
                    ),
                },
                (
                    "entitlements",
                    "temporary-exception.files.home-relative-path.read-only",
                    "single-item string array",
                ),
            ),
            (
                "sandbox-wrong-type-string",
                {
                    "com.apple.security.app-sandbox": "true",
                    "com.apple.security.temporary-exception.files.home-relative-path.read-only": [
                        "/Library/Application Support/Kontext/",
                    ],
                },
                (
                    "entitlements",
                    "com.apple.security.app-sandbox",
                    "boolean true",
                ),
            ),
        )
        for name, entitlements, messages in variants:
            with self.subTest(case=name):
                app = self.new_bundle(f"entitlements-{name}")
                path = self.root / f"entitlements-{name}.plist"
                path.write_bytes(plistlib.dumps(entitlements))
                self.sign_appex(app, entitlements_path=path)
                self.run_codesign("--force", "--sign", "-", "--timestamp=none", app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                for message in messages:
                    self.assertIn(message, result.stderr)

    def test_varied_xml_formatting_and_checksum_order_pass_in_both_modes(self):
        for mode, directory, arguments in self.artifact_modes():
            length = (directory / self.dmg_name).stat().st_size
            formatted = f"""<?xml version='1.0' encoding='UTF-8'?>
<rss version='2.0'
     xmlns:sparkle='http://www.andymatuschak.org/xml-namespaces/sparkle'>
  <channel>
    <link>
      https://github.com/xonika9/kontext-macos
    </link>
    <item>
      <sparkle:shortVersionString>
        26.11.22.1
      </sparkle:shortVersionString>
      <sparkle:version>26.11.22.1</sparkle:version>
      <enclosure
        type='application/octet-stream'
        sparkle:edSignature='{TEST_SIGNATURE}'
        length='{length}'
        url='https://github.com/xonika9/kontext-macos/releases/download/v26.11.22.1/Kontext-26.11.22.1.dmg' />
    </item>
  </channel>
</rss>
"""
            self.write_appcast(directory, formatted)
            for order in (
                (self.dmg_name, "appcast.xml"),
                ("appcast.xml", self.dmg_name),
            ):
                with self.subTest(mode=mode, order=order):
                    self.write_checksums(directory, order=order)
                    result = self.run_script("verify-release-artifacts.sh", *arguments)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_fields_split_across_two_items_are_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace(
                "<enclosure ",
                "</item>\n    <item>\n      <enclosure ",
                1,
            )
            self.write_appcast(directory, xml)

        self.assert_verification_fails_in_both_modes(mutate, "exactly one update <item>")

    def test_false_match_inside_xml_comment_is_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace(
                "<sparkle:version>26.11.22.1</sparkle:version>",
                "<!-- <sparkle:version>26.11.22.1</sparkle:version> -->\n"
                "      <sparkle:version>26.11.1.1</sparkle:version>",
                1,
            )
            self.write_appcast(directory, xml)

        self.assert_verification_fails_in_both_modes(
            mutate, "does not describe version 26.11.22.1"
        )

    def test_malformed_appcast_xml_is_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace("</channel>", "", 1)
            self.write_appcast(directory, xml)

        self.assert_verification_fails_in_both_modes(mutate, "not valid XML")

    def test_plain_http_links_are_rejected(self):
        def mutate_download(directory):
            xml = self.appcast_xml(directory).replace(
                'url="https://', 'url="http://', 1
            )
            self.write_appcast(directory, xml)

        def mutate_release_notes(directory):
            xml = self.appcast_xml(directory).replace(
                "<sparkle:releaseNotesLink>https://",
                "<sparkle:releaseNotesLink>http://",
                1,
            )
            self.write_appcast(directory, xml)

        for label, mutate in (
            ("download", mutate_download),
            ("release notes", mutate_release_notes),
        ):
            with self.subTest(link=label):
                self.assert_verification_fails_in_both_modes(
                    mutate, "plain HTTP address"
                )

    def test_enclosure_url_and_byte_length_must_match_exactly(self):
        def mutate_url(directory):
            xml = self.appcast_xml(directory).replace(
                "/v26.11.22.1/Kontext-26.11.22.1.dmg",
                "/v26.11.22.2/Kontext-26.11.22.2.dmg",
                1,
            )
            self.write_appcast(directory, xml)

        def mutate_length(directory):
            length = (directory / self.dmg_name).stat().st_size
            xml = self.appcast_xml(directory).replace(
                f'length="{length}"', f'length="{length + 1}"', 1
            )
            self.write_appcast(directory, xml)

        for label, mutate, reason in (
            ("url", mutate_url, "does not point at"),
            ("length", mutate_length, "does not match disk image size"),
        ):
            with self.subTest(field=label):
                self.assert_verification_fails_in_both_modes(mutate, reason)

    def test_two_matching_enclosures_are_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory)
            start = xml.index("<enclosure ")
            end = xml.index("/>", start) + 2
            enclosure = xml[start:end]
            self.write_appcast(directory, xml.replace(enclosure, enclosure + "\n      " + enclosure, 1))

        self.assert_verification_fails_in_both_modes(
            mutate, "exactly one enclosure; found 2"
        )

    def test_checksum_set_must_contain_exactly_the_expected_entries_in_both_modes(self):
        def without(name):
            def mutate(directory):
                checksums = directory / "SHA256SUMS"
                lines = checksums.read_text().splitlines()
                checksums.write_text("".join(
                    line + "\n" for line in lines if not line.endswith("  " + name)
                ))
            return mutate

        def extra(directory):
            checksums = directory / "SHA256SUMS"
            checksums.write_text(checksums.read_text() + "0" * 64 + "  extra.txt\n")

        def duplicate(directory):
            checksums = directory / "SHA256SUMS"
            lines = checksums.read_text().splitlines()
            checksums.write_text("\n".join(lines + [lines[0]]) + "\n")

        def malformed(directory):
            checksums = directory / "SHA256SUMS"
            lines = checksums.read_text().splitlines()
            lines[0] = "not-a-checksum  " + self.dmg_name
            checksums.write_text("\n".join(lines) + "\n")

        def wrong_digest(directory):
            checksums = directory / "SHA256SUMS"
            lines = checksums.read_text().splitlines()
            _, name = lines[0].split("  ", 1)
            lines[0] = "0" * 64 + "  " + name
            checksums.write_text("\n".join(lines) + "\n")

        for label, mutate, reason in (
            ("missing appcast", without("appcast.xml"), "missing an entry for: appcast.xml"),
            ("missing dmg", without(self.dmg_name), "missing an entry for: " + self.dmg_name),
            ("extra", extra, "unexpected extra entry on line 3"),
            ("duplicate", duplicate, "duplicate entry for: " + self.dmg_name),
            ("malformed", malformed, "malformed entry on line 1"),
            ("wrong digest", wrong_digest, "Checksums do not match the artifacts"),
        ):
            with self.subTest(case=label):
                self.assert_verification_fails_in_both_modes(mutate, reason)

    def test_checksum_entries_are_validated_before_shasum_runs(self):
        fake_bin = self.root / "fake-bin"
        fake_bin.mkdir()
        marker = self.root / "shasum-ran"
        self.write_executable(
            fake_bin / "shasum", f"#!/bin/sh\ntouch '{marker}'\nexit 0\n"
        )
        env = dict(os.environ, PATH=str(fake_bin) + os.pathsep + os.environ["PATH"])
        for mode, directory, arguments in self.artifact_modes():
            with self.subTest(mode=mode):
                (directory / "SHA256SUMS").write_text("not a checksum line\n")
                result = self.run_script(
                    "verify-release-artifacts.sh", *arguments, env=env
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("malformed entry on line 1", result.stderr)
                self.assertFalse(marker.exists())

    def test_verification_redacts_untrusted_values_and_external_tool_output(self):
        marker = "SENSITIVE-MARKER-9F8E7D6C"

        def mutate_http_url(directory):
            xml = self.appcast_xml(directory).replace(
                'url="https://',
                f'url="http://example.invalid/{marker}/',
                1,
            )
            self.write_appcast(directory, xml)

        def mutate_non_https_link(directory):
            xml = self.appcast_xml(directory).replace(
                "<sparkle:releaseNotesLink>https://github.com/xonika9/kontext-macos/blob/main/CHANGELOG.md</sparkle:releaseNotesLink>",
                f"<sparkle:releaseNotesLink>ftp://example.invalid/{marker}</sparkle:releaseNotesLink>",
                1,
            )
            self.write_appcast(directory, xml)

        def mutate_length(directory):
            length = (directory / self.dmg_name).stat().st_size
            xml = self.appcast_xml(directory).replace(
                f'length="{length}"', f'length="{marker}"', 1
            )
            self.write_appcast(directory, xml)

        def mutate_extra_filename(directory):
            checksums = directory / "SHA256SUMS"
            checksums.write_text(
                checksums.read_text() + "0" * 64 + f"  {marker}.txt\n"
            )

        def mutate_malformed_checksum(directory):
            (directory / "SHA256SUMS").write_text(f"{marker}  {self.dmg_name}\n")

        cases = (
            ("http-url", mutate_http_url, "plain HTTP address"),
            ("non-https-link", mutate_non_https_link, "link is not HTTPS"),
            ("length", mutate_length, "does not match disk image size"),
            ("extra-filename", mutate_extra_filename, "unexpected extra entry on line 3"),
            ("malformed-checksum", mutate_malformed_checksum, "malformed entry on line 1"),
        )
        for label, mutate, reason in cases:
            for mode, directory, arguments in self.artifact_modes():
                with self.subTest(case=label, mode=mode):
                    mutate(directory)
                    result = self.run_script("verify-release-artifacts.sh", *arguments)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(reason, result.stderr)
                    self.assertNotIn(marker, result.stdout + result.stderr)

        # Stubbed external verifier stdout/stderr must never leak on failure.
        original_sign_update = (self.tools / "sign_update").read_text()
        try:
            self.write_executable(
                self.tools / "sign_update",
                f"#!/bin/zsh\nprint -r -- 'STDOUT-{marker}'\nprint -u2 -r -- 'STDERR-{marker}'\nexit 1\n",
            )
            for mode, directory, arguments in self.artifact_modes():
                with self.subTest(case="sign-update-output", mode=mode):
                    result = self.run_script("verify-release-artifacts.sh", *arguments)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("published signature", result.stderr)
                    self.assertNotIn(marker, result.stdout + result.stderr)
        finally:
            self.write_executable(self.tools / "sign_update", original_sign_update)

        fake_bin = self.root / "fake-shasum-bin"
        fake_bin.mkdir()
        self.write_executable(
            fake_bin / "shasum",
            f"#!/bin/sh\necho 'STDOUT-{marker}'\necho 'STDERR-{marker}' >&2\nexit 1\n",
        )
        env = dict(os.environ, PATH=str(fake_bin) + os.pathsep + os.environ["PATH"])
        for mode, directory, arguments in self.artifact_modes():
            with self.subTest(case="shasum-output", mode=mode):
                result = self.run_script(
                    "verify-release-artifacts.sh", *arguments, env=env
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Checksums do not match", result.stderr)
                self.assertNotIn(marker, result.stdout + result.stderr)

    def test_malformed_signature_fails_before_invoking_external_verifier(self):
        verifier_ran = self.root / "sign-update-ran"
        self.write_executable(
            self.tools / "sign_update",
            f"#!/bin/zsh\ntouch '{verifier_ran}'\nexit 0\n",
        )
        malformed_signatures = (
            ("plain-text", "invalid-signature-MARKER"),
            ("option-like", "--verify"),
            ("32-byte-base64", base64.b64encode(bytes(32)).decode()),
            ("63-byte-base64", base64.b64encode(bytes(63)).decode()),
            ("65-byte-base64", base64.b64encode(bytes(65)).decode()),
            ("invalid-chars", "!" * 86 + "=="),
            ("embedded-space", TEST_SIGNATURE[:40] + " " + TEST_SIGNATURE[40:]),
        )
        for label, bad_signature in malformed_signatures:
            for mode, directory, arguments in self.artifact_modes():
                with self.subTest(case=label, mode=mode):
                    verifier_ran.unlink(missing_ok=True)
                    self.write_appcast(
                        directory,
                        self.appcast_xml(directory, signature=bad_signature),
                    )
                    result = self.run_script("verify-release-artifacts.sh", *arguments)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("malformed EdDSA signature", result.stderr)
                    self.assertNotIn(bad_signature, result.stdout + result.stderr)
                    self.assertFalse(verifier_ran.exists())

    def test_secret_scan_rejects_pem_keys_and_token_prefixes_in_both_modes(self):
        secrets = (
            ("pem-rsa", "-----BEGIN RSA " + "PRIVATE KEY-----"),
            ("pem-openssh", "-----BEGIN OPENSSH " + "PRIVATE KEY-----"),
            ("pem-generic", "-----BEGIN " + "PRIVATE KEY-----"),
            ("ghp", "ghp_" + "A" * 24),
            ("github-pat", "github_pat_" + "B" * 24),
            ("sk", "sk-" + "C" * 24),
            ("sk-proj", "sk-proj-" + "D" * 24),
            ("aws-akia", "AKIA" + "0123456789ABCDEF"),
            ("slack", "xoxb-" + "1234567890-abcdef"),
            ("google-api", "AIza" + "E" * 35),
        )
        for label, secret in secrets:
            for mode, directory, arguments in self.artifact_modes():
                for location in ("appcast", "release-notes"):
                    with self.subTest(label=label, mode=mode, location=location):
                        self.make_artifacts(directory)
                        if location == "appcast":
                            appcast = directory / "appcast.xml"
                            appcast.write_text(
                                appcast.read_text().replace(
                                    "</item>",
                                    f"      <description>{secret}</description>\n    </item>",
                                    1,
                                )
                            )
                            self.write_checksums(directory)
                            if mode == "local":
                                (directory / "RELEASE_NOTES.md").write_text("Fixture notes\n")
                            artifact_name = "appcast.xml"
                        else:
                            (directory / "RELEASE_NOTES.md").write_text(
                                f"Fixture notes\n{secret}\n"
                            )
                            artifact_name = "RELEASE_NOTES.md"
                        result = self.run_script(
                            "verify-release-artifacts.sh", *arguments
                        )
                        self.assertNotEqual(result.returncode, 0)
                        self.assertIn(artifact_name, result.stderr)
                        self.assertNotIn(secret, result.stdout + result.stderr)


FAKE_APP_SCRIPT = r'''#!/usr/bin/env python3
import fcntl
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

home = Path(os.environ["HOME"])
support_dir = home / "Library/Application Support/Kontext"
lock_path = support_dir / "dev.gotacat.Kontext.instance.lock"
token_path = support_dir / "ipc.token"
state = Path(os.environ["FAKE_APP_STATE"])
scenario = os.environ.get("FAKE_APP_SCENARIO", "normal")
role = os.environ.get("FAKE_APP_ROLE", "launch")


def log(message):
    with open(state / "events.log", "a") as handle:
        handle.write("{} {}\n".format(os.getpid(), message))


def install_handlers():
    def handler(signum, frame):
        log("signal {}".format(signum))
        with open(state / "signal.marker", "a") as handle:
            handle.write("{} {}\n".format(os.getpid(), signum))
        sys.exit(128 + signum)
    signal.signal(signal.SIGTERM, handler)
    signal.signal(signal.SIGINT, handler)


if role == "foreign_holder":
    os.makedirs(support_dir, exist_ok=True)
    descriptor = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
    install_handlers()
    (state / "foreign.pid").write_text("{}\n".format(os.getpid()))
    log("foreign_claimed")
    (state / "foreign.locked").write_text("locked\n")
    while True:
        time.sleep(1)

launches = state / "launches"
count = int(launches.read_text()) if launches.exists() else 0
count += 1
launches.write_text(str(count))
log("launch {} {} skip_registration={}".format(
    count, scenario, os.environ.get("KONTEXT_SMOKE_SKIP_REGISTRATION", "")))
if count == 1:
    (state / "primary.pid").write_text("{}\n".format(os.getpid()))
elif count == 2:
    (state / "second.pid").write_text("{}\n".format(os.getpid()))

if scenario == "concurrent_foreign":
    child_env = dict(os.environ, FAKE_APP_ROLE="foreign_holder")
    subprocess.Popen(
        [sys.executable, __file__],
        env=child_env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    deadline = time.monotonic() + 5
    while not (state / "foreign.locked").exists():
        if time.monotonic() > deadline:
            log("foreign_start_timeout")
            sys.exit(2)
        time.sleep(0.02)
    log("foreign_ready")

if scenario == "hung_second" and count >= 2:
    install_handlers()
    log("second_hung")
    while True:
        time.sleep(1)

os.makedirs(support_dir, exist_ok=True)
descriptor = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
try:
    fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    os.close(descriptor)
    log("secondary_exit")
    sys.exit(0)

token_value = "a" * 64
token_fixture = state / "fixture.token"
if token_fixture.exists():
    token_value = token_fixture.read_text().strip()
token_mode = int(os.environ.get("FAKE_APP_TOKEN_MODE", "0600"), 8)
if scenario == "symlink_token":
    backing = state / "symlink-target.token"
    backing.write_text(token_value)
    os.chmod(backing, 0o600)
    if token_path.exists() or token_path.is_symlink():
        token_path.unlink()
    os.symlink(backing, token_path)
else:
    token_path.write_text(token_value)
    os.chmod(token_path, token_mode)
install_handlers()
log("primary_claimed")
while True:
    time.sleep(1)
'''

FAKE_DISPATCHER_SCRIPT = r'''#!/usr/bin/env python3
import os
from pathlib import Path
import sys
import urllib.parse

home = Path(os.environ["HOME"])
state = Path(os.environ["FAKE_APP_STATE"])


def log(message):
    with open(state / "events.log", "a") as handle:
        handle.write("{} {}\n".format(os.getpid(), message))


if len(sys.argv) != 2:
    log("dispatch_bad_argc {}".format(len(sys.argv)))
    sys.exit(2)

target_app = sys.argv[1]
url = sys.stdin.read().strip()
token_fixture = state / "fixture.token"
marker = token_fixture.read_text().strip() if token_fixture.exists() else ""

if marker:
    if any(marker in arg for arg in sys.argv):
        log("token_leaked_in_argv")
        sys.exit(1)
    if any(marker in k or marker in v for k, v in os.environ.items()):
        log("token_leaked_in_env")
        sys.exit(1)

if os.environ.get("FAKE_DISPATCHER_FAIL") == "1":
    log("dispatch_forced_failure")
    sys.exit(1)

parsed = urllib.parse.urlparse(url)
query = urllib.parse.parse_qs(parsed.query)
log("dispatch_target {}".format(target_app))
log("dispatch {}".format(parsed.scheme + "://" + parsed.netloc))
if parsed.scheme != "kontext" or parsed.netloc != "run":
    sys.exit(0)
token_path = home / "Library/Application Support/Kontext/ipc.token"
token = token_path.read_text().strip() if token_path.exists() else ""
supplied = query.get("token", [""])[0]
if not token or supplied != token:
    log("open_rejected")
    sys.exit(0)
if query.get("action", [""])[0] != "createFile":
    log("open_ignored")
    sys.exit(0)
target = query.get("target", [""])[0]
if not target or not os.path.isdir(target):
    log("open_missing_target")
    sys.exit(0)
extension = "md" if query.get("template", [""])[0] == "md" else "txt"
index = 1
while True:
    name = "Untitled.{}".format(extension) if index == 1 else "Untitled {}.{}".format(index, extension)
    candidate = Path(target) / name
    if not candidate.exists():
        candidate.write_text("")
        log("open_created {}".format(name))
        break
    index += 1
sys.exit(0)
'''

FAKE_PLUGINKIT_SCRIPT = r'''#!/bin/sh
state="$FAKE_APP_STATE"
echo "pluginkit $*" >> "$state/events.log"
case "$1" in
  -a)
    printf '%s\n' "$2" > "$state/pluginkit.added"
    ;;
  -r)
    rm -f "$state/pluginkit.added"
    ;;
  -m)
    id=""
    shift
    while [ $# -gt 0 ]; do
      if [ "$1" = "-i" ]; then
        id="$2"
        shift
      fi
      shift
    done
    if [ -f "$state/pluginkit.added" ]; then
      printf '+   %s(26.11.22.1) %s\n' "$id" "$(cat "$state/pluginkit.added")"
    fi
    ;;
esac
exit 0
'''


class SmokeTestScriptTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="kontext-smoke-tests-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.home = self.root / "home"
        self.home.mkdir()
        self.tmpdir = self.root / "tmp"
        self.tmpdir.mkdir()
        self.scripts = self.root / "scripts"
        self.scripts.mkdir()
        for name in ("release-metadata.sh", "smoke-test-app.sh"):
            shutil.copy2(REPOSITORY / "scripts" / name, self.scripts / name)
        resources = self.root / "Sources/Kontext/Resources"
        resources.mkdir(parents=True)
        extension_resources = self.root / "Sources/KontextFinderSync/Resources"
        extension_resources.mkdir(parents=True)
        self.host_values = {
            "CFBundleIdentifier": "dev.gotacat.Kontext",
            "CFBundleDisplayName": "Kontext",
            "CFBundleExecutable": "Kontext",
            "CFBundleIconFile": "Kontext.icns",
            "CFBundlePackageType": "APPL",
            "LSUIElement": True,
            "LSMinimumSystemVersion": "26.0",
            "CFBundleURLTypes": [{
                "CFBundleURLName": "dev.gotacat.Kontext.url",
                "CFBundleURLSchemes": ["kontext"],
            }],
            "SUFeedURL": CANONICAL_FEED_URL,
            "SUPublicEDKey": TEST_PUBLIC_KEY,
            "SUEnableAutomaticChecks": True,
            "SUAutomaticallyUpdate": False,
            "SUScheduledCheckInterval": 86400,
            "CFBundleShortVersionString": HOST_VERSION,
            "CFBundleVersion": HOST_VERSION,
        }
        self.extension_values = {
            "CFBundleIdentifier": "dev.gotacat.Kontext.FinderSync",
            "CFBundleDisplayName": "Kontext",
            "CFBundleExecutable": "KontextFinderSync",
            "CFBundlePackageType": "XPC!",
            "LSMinimumSystemVersion": "26.0",
            "CFBundleShortVersionString": EXTENSION_VERSION,
            "CFBundleVersion": EXTENSION_VERSION,
            "NSExtension": {
                "NSExtensionPointIdentifier": "com.apple.FinderSync",
                "NSExtensionPrincipalClass": "KontextFinderSync",
            },
        }
        (resources / "Kontext-Info.plist").write_bytes(plistlib.dumps(self.host_values))
        (extension_resources / "KontextFinderSync-Info.plist").write_bytes(
            plistlib.dumps(self.extension_values)
        )
        for language in ("ru", "en"):
            host_lproj = resources / f"{language}.lproj"
            host_lproj.mkdir()
            (host_lproj / "Localizable.strings").write_text(
                LOCALIZATION_TABLES[("host", language)]
            )
            ext_lproj = extension_resources / f"{language}.lproj"
            ext_lproj.mkdir()
            (ext_lproj / "Localizable.strings").write_text(
                LOCALIZATION_TABLES[("extension", language)]
            )
        self.entitlements_file = self.root / "entitlements.plist"
        self.entitlements_file.write_bytes(plistlib.dumps(ENTITLEMENTS))

        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.write_executable(self.bin / "codesign", '''#!/bin/sh
case " $* " in
  *" --entitlements "*) cat "$FAKE_ENTITLEMENTS_FILE" ;;
  *" -dv "*) echo "CodeDirectory v=20500 size=518 flags=0x10002(adhoc,runtime) hashes=5+7 location=embedded" >&2 ;;
esac
exit 0
''')
        self.write_executable(self.bin / "lipo", "#!/bin/sh\necho arm64\n")
        self.write_executable(self.bin / "nm", "#!/bin/sh\necho _NSExtensionMain\n")
        self.write_executable(self.bin / "open", '''#!/bin/sh
echo "unexpected_open_called" >> "$FAKE_APP_STATE/events.log"
exit 1
''')
        self.dispatcher = self.bin / "dispatch-url"
        self.write_executable(self.dispatcher, FAKE_DISPATCHER_SCRIPT)
        self.write_executable(self.bin / "otool", '''#!/bin/sh
flag="$1"
target="$2"
case "$flag:$target" in
  -l:*Contents/MacOS/Kontext)
    cat <<'EOF'
Load command 0
          cmd LC_RPATH
      cmdsize 40
         path @executable_path/../Frameworks (offset 12)
EOF
    ;;
  -L:*Contents/MacOS/Kontext)
    printf '%s:\n\t@rpath/Sparkle.framework/Versions/B/Sparkle (compatibility version 2.9.0, current version 2094.0.0)\n' "$target"
    ;;
  -l:*KontextFinderSync)
    cat <<'EOF'
Load command 0
          cmd LC_RPATH
      cmdsize 32
         path /usr/lib/swift (offset 12)
EOF
    ;;
  -L:*KontextFinderSync)
    printf '%s:\n\t/System/Library/Frameworks/FinderSync.framework/Versions/A/FinderSync (compatibility version 1.0.0, current version 1.0.0)\n' "$target"
    ;;
  *)
    exit 1
    ;;
esac
''')
        self.write_executable(self.bin / "pluginkit", FAKE_PLUGINKIT_SCRIPT)
        self.write_executable(self.bin / "lsregister", '''#!/bin/sh
echo "lsregister $*" >> "$FAKE_APP_STATE/events.log"
exit 0
''')
        self.state = self.root / "state"
        self.state.mkdir()
        self.addCleanup(self.cleanup_fixture_processes)

        self.app = self.root / "Path With Spaces/Kontext.app"
        contents = self.app / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        (contents / "Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc").mkdir(parents=True)
        (contents / "Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc").mkdir(parents=True)
        (contents / "Resources/Kontext.icns").write_bytes(b"fixture icon")
        for language in ("ru", "en"):
            language_dir = contents / f"Resources/{language}.lproj"
            language_dir.mkdir()
            (language_dir / "Localizable.strings").write_text(
                LOCALIZATION_TABLES[("host", language)]
            )
        (contents / "Info.plist").write_bytes(plistlib.dumps(self.host_values))
        self.write_executable(contents / "MacOS/Kontext", FAKE_APP_SCRIPT)

        appex = contents / "PlugIns/KontextFinderSync.appex"
        (appex / "Contents/MacOS").mkdir(parents=True)
        (appex / "Contents/Resources").mkdir()
        (appex / "Contents/Info.plist").write_bytes(
            plistlib.dumps(self.extension_values)
        )
        for language in ("ru", "en"):
            language_dir = appex / f"Contents/Resources/{language}.lproj"
            language_dir.mkdir()
            (language_dir / "Localizable.strings").write_text(
                LOCALIZATION_TABLES[("extension", language)]
            )
        self.write_executable(
            appex / "Contents/MacOS/KontextFinderSync", "#!/bin/sh\nexit 0\n"
        )
        self.lock_path = (
            self.home / "Library/Application Support/Kontext"
            / "dev.gotacat.Kontext.instance.lock"
        )

    def write_executable(self, path, text):
        path.write_text(text)
        path.chmod(0o755)

    def run_smoke(self, scenario, extra_env=None, app_path=None):
        env = dict(
            os.environ,
            HOME=str(self.home),
            TMPDIR=str(self.tmpdir),
            KONTEXT_SMOKE_STATIC_ONLY="0",
            KONTEXT_SMOKE_URL_DISPATCHER=str(self.dispatcher),
            PATH=str(self.bin) + os.pathsep + os.environ["PATH"],
            FAKE_APP_SCENARIO=scenario,
            FAKE_APP_STATE=str(self.state),
            FAKE_ENTITLEMENTS_FILE=str(self.entitlements_file),
        )
        if extra_env:
            env.update(extra_env)
        target = self.app if app_path is None else app_path
        return subprocess.run(
            ["/bin/zsh", str(self.scripts / "smoke-test-app.sh"), str(target)],
            cwd=self.root, env=env, text=True, capture_output=True, timeout=30,
        )

    def read_pid(self, name):
        path = self.state / name
        return int(path.read_text().strip())

    def process_running(self, pid):
        result = subprocess.run(
            ["/bin/ps", "-p", str(pid), "-o", "stat="],
            text=True, capture_output=True,
        )
        state = result.stdout.strip()
        return result.returncode == 0 and bool(state) and not state.startswith("Z")

    def wait_not_running(self, pid, timeout=2):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if not self.process_running(pid):
                return True
            time.sleep(0.05)
        return not self.process_running(pid)

    def cleanup_fixture_processes(self):
        for marker in self.state.glob("*.pid"):
            try:
                pid = int(marker.read_text().strip())
            except (OSError, ValueError):
                continue
            result = subprocess.run(
                ["/bin/ps", "-p", str(pid), "-o", "command="],
                text=True, capture_output=True,
            )
            if str(self.app) not in result.stdout and str(self.app.resolve()) not in result.stdout:
                continue
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            self.wait_not_running(pid)

    def test_smoke_test_passes_for_bundle_path_with_spaces(self):
        token_marker = "c0ffee0123456789" * 4
        (self.state / "fixture.token").write_text(token_marker)
        result = self.run_smoke("normal")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"Smoke test passed: {self.app.resolve()}", result.stdout)
        self.assertNotIn(token_marker, result.stdout)
        self.assertNotIn(token_marker, result.stderr)
        events = (self.state / "events.log").read_text()
        self.assertNotIn(token_marker, events)
        self.assertNotIn("token_leaked_in_argv", events)
        self.assertNotIn("token_leaked_in_env", events)
        self.assertNotIn("unexpected_open_called", events)
        self.assertIn(f"dispatch_target {self.app.resolve()}", events)
        self.assertIn("launch 1 normal skip_registration=1", events)
        self.assertIn("primary_claimed", events)
        self.assertIn("launch 2 normal skip_registration=1", events)
        self.assertIn("secondary_exit", events)
        self.assertIn("open_created Untitled.md", events)
        self.assertIn("open_created Untitled 2.md", events)
        self.assertIn("open_rejected", events)
        self.assertIn("lsregister -f", events)
        self.assertIn("lsregister -u", events)
        self.assertIn("pluginkit -a", events)
        self.assertIn("pluginkit -r", events)
        self.assertFalse((self.state / "pluginkit.added").exists())
        self.assertEqual(list(self.tmpdir.iterdir()), [])
        primary_pid = self.read_pid("primary.pid")
        second_pid = self.read_pid("second.pid")
        self.assertTrue(self.wait_not_running(primary_pid))
        self.assertTrue(self.wait_not_running(second_pid))
        signals = (self.state / "signal.marker").read_text()
        self.assertIn(f"{primary_pid} 15", signals)
        self.assertNotIn(f"{second_pid} ", signals)

    def test_smoke_test_never_leaks_ipc_token_on_dispatcher_failure(self):
        token_marker = "baddcafe98765432" * 4
        (self.state / "fixture.token").write_text(token_marker)
        result = self.run_smoke(
            "normal", extra_env={"FAKE_DISPATCHER_FAIL": "1"}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Could not dispatch a kontext URL to target application", result.stderr)
        self.assertNotIn(token_marker, result.stdout)
        self.assertNotIn(token_marker, result.stderr)
        events = (self.state / "events.log").read_text()
        self.assertNotIn(token_marker, events)
        self.assertNotIn("token_leaked_in_argv", events)
        self.assertNotIn("token_leaked_in_env", events)
        self.assertIn("dispatch_forced_failure", events)
        self.assertTrue(self.wait_not_running(self.read_pid("primary.pid")))

    def test_smoke_test_rejects_broad_ipc_token_permissions_before_dispatch(self):
        token_marker = "feedface13572468" * 4
        (self.state / "fixture.token").write_text(token_marker)
        result = self.run_smoke(
            "normal", extra_env={"FAKE_APP_TOKEN_MODE": "0644"}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("0600", result.stderr)
        self.assertIn("0644", result.stderr)
        self.assertNotIn(token_marker, result.stdout)
        self.assertNotIn(token_marker, result.stderr)
        events = (self.state / "events.log").read_text()
        self.assertNotIn("dispatch_target", events)
        self.assertNotIn("lsregister", events)
        self.assertNotIn("pluginkit", events)
        self.assertTrue(self.wait_not_running(self.read_pid("primary.pid")))

    def test_smoke_test_rejects_symlink_ipc_token_before_dispatch(self):
        token_marker = "faceb00c24681357" * 4
        (self.state / "fixture.token").write_text(token_marker)
        result = self.run_smoke("symlink_token")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("must not be a symlink", result.stderr)
        self.assertNotIn(token_marker, result.stdout)
        self.assertNotIn(token_marker, result.stderr)
        events = (self.state / "events.log").read_text()
        self.assertNotIn("dispatch_target", events)
        self.assertNotIn("lsregister", events)
        self.assertNotIn("pluginkit", events)
        self.assertTrue(self.wait_not_running(self.read_pid("primary.pid")))

    def test_smoke_test_rejects_installed_copy_in_full_mode_but_allows_static_only(self):
        system_apps = self.root / "Applications"
        system_installed = system_apps / "Kontext.app"
        shutil.copytree(self.app, system_installed)

        user_installed = self.home / "Applications/Kontext.app"
        shutil.copytree(self.app, user_installed)

        cases = (
            (
                "system /Applications",
                system_installed,
                {"KONTEXT_SMOKE_SYSTEM_APPLICATIONS_DIR": str(system_apps)},
            ),
            (
                "user ~/Applications",
                user_installed,
                {},
            ),
        )
        for label, installed_app, base_env in cases:
            with self.subTest(location=label):
                events_log = self.state / "events.log"
                if events_log.exists():
                    events_log.unlink()

                full_result = self.run_smoke(
                    "normal", extra_env=base_env, app_path=installed_app
                )
                self.assertNotEqual(full_result.returncode, 0)
                self.assertIn("Refusing to run full smoke test against an installed copy", full_result.stderr)
                self.assertIn("KONTEXT_SMOKE_STATIC_ONLY=1", full_result.stderr)
                self.assertFalse(events_log.exists())

                static_env = dict(base_env, KONTEXT_SMOKE_STATIC_ONLY="1")
                static_result = self.run_smoke(
                    "normal", extra_env=static_env, app_path=installed_app
                )
                self.assertEqual(
                    static_result.returncode, 0, static_result.stdout + static_result.stderr
                )
                self.assertIn(
                    f"Static checks passed: {installed_app.resolve()}",
                    static_result.stdout,
                )
                self.assertFalse(events_log.exists())

    def test_default_swift_dispatcher_receives_url_over_stdin_without_leaking_token(self):
        token_marker = "a1b2c3d4e5f60718" * 4
        (self.state / "fixture.token").write_text(token_marker)
        self.write_executable(
            self.bin / "swift",
            r'''#!/usr/bin/env python3
import os
from pathlib import Path
import subprocess
import sys

state = Path(os.environ["FAKE_APP_STATE"])
script_path = Path(sys.argv[1])
target_app = sys.argv[2]
script_text = script_path.read_text()
marker = (state / "fixture.token").read_text().strip()

assert "NSWorkspace.shared.open" in script_text
assert "withApplicationAt:" in script_text
assert marker not in script_text
assert not any(marker in arg for arg in sys.argv)
assert not any(marker in k or marker in v for k, v in os.environ.items())

dispatcher = Path(os.environ["FAKE_DELEGATE_DISPATCHER"])
proc = subprocess.run(
    [str(dispatcher), target_app],
    input=sys.stdin.read(),
    text=True,
    capture_output=True,
)
sys.exit(proc.returncode)
''',
        )
        result = self.run_smoke(
            "normal",
            extra_env={
                "KONTEXT_SMOKE_URL_DISPATCHER": "",
                "FAKE_DELEGATE_DISPATCHER": str(self.dispatcher),
            },
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn(token_marker, result.stdout)
        self.assertNotIn(token_marker, result.stderr)
        events = (self.state / "events.log").read_text()
        self.assertNotIn(token_marker, events)
        self.assertNotIn("unexpected_open_called", events)
        self.assertIn(f"dispatch_target {self.app.resolve()}", events)
        self.assertIn("open_created Untitled.md", events)
        self.assertIn("open_created Untitled 2.md", events)
        self.assertIn("open_rejected", events)
        self.assertEqual(list(self.tmpdir.iterdir()), [])

    def test_static_only_skips_launching_and_registration(self):
        result = self.run_smoke(
            "normal", extra_env={"KONTEXT_SMOKE_STATIC_ONLY": "1"}
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"Static checks passed: {self.app.resolve()}", result.stdout)
        self.assertFalse((self.state / "events.log").exists())
        self.assertEqual(list(self.tmpdir.iterdir()), [])

    def test_smoke_test_detects_already_busy_session_without_launching(self):
        self.lock_path.parent.mkdir(parents=True, exist_ok=True)
        descriptor = os.open(self.lock_path, os.O_CREAT | os.O_RDWR, 0o600)
        self.addCleanup(os.close, descriptor)
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)

        result = self.run_smoke("normal")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("dev.gotacat.Kontext", result.stderr)
        self.assertIn(str(self.lock_path), result.stderr)
        self.assertIn("owns this user session", result.stderr)
        self.assertFalse((self.state / "events.log").exists())
        probe = os.open(self.lock_path, os.O_RDWR)
        self.addCleanup(os.close, probe)
        with self.assertRaises(BlockingIOError):
            fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_concurrent_foreign_launch_is_never_signaled(self):
        result = self.run_smoke("concurrent_foreign")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Application exited during smoke test", result.stderr)
        foreign_pid = self.read_pid("foreign.pid")
        self.assertTrue(self.process_running(foreign_pid))
        self.assertFalse((self.state / "signal.marker").exists())
        events = (self.state / "events.log").read_text()
        self.assertIn("foreign_claimed", events)
        self.assertIn("secondary_exit", events)
        self.assertTrue(self.wait_not_running(self.read_pid("primary.pid")))

    def test_hung_second_instance_times_out_and_cleans_up_owned_processes(self):
        started = time.monotonic()
        result = self.run_smoke("hung_second")
        elapsed = time.monotonic() - started
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Second instance did not exit within 5 seconds", result.stderr)
        self.assertGreaterEqual(elapsed, 4.0)
        self.assertLess(elapsed, 15.0)
        events = (self.state / "events.log").read_text()
        self.assertIn("second_hung", events)
        primary_pid = self.read_pid("primary.pid")
        second_pid = self.read_pid("second.pid")
        self.assertTrue(self.wait_not_running(primary_pid))
        self.assertTrue(self.wait_not_running(second_pid))
        self.assertIn(f"{primary_pid} signal 15", events)
        self.assertIn(f"{second_pid} signal 15", events)

    def test_unclear_ownership_aborts_without_signaling(self):
        ps_wrapper = self.bin / "ps"
        self.write_executable(ps_wrapper, '''#!/usr/bin/env python3
import os
import subprocess
import sys

args = sys.argv[1:]
marker = os.environ.get("FAKE_PS_STATE")
if marker and "-o" in args and any(arg.startswith("lstart") for arg in args):
    count = int(open(marker).read()) if os.path.exists(marker) else 0
    if count >= 1:
        print("Thu Jan  1 00:00:00 1970")
        sys.exit(0)
    with open(marker, "w") as handle:
        handle.write(str(count + 1))
result = subprocess.run(["/bin/ps", *args], text=True, capture_output=True)
sys.stdout.write(result.stdout)
sys.stderr.write(result.stderr)
sys.exit(result.returncode)
''')
        result = self.run_smoke(
            "unclear_ownership",
            extra_env={"FAKE_PS_STATE": str(self.state / "ps-lstart-count")},
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Cannot verify ownership", result.stderr)
        self.assertIn("Refusing to signal process", result.stderr)
        primary_pid = self.read_pid("primary.pid")
        self.assertTrue(self.process_running(primary_pid))
        self.assertFalse((self.state / "signal.marker").exists())


if __name__ == "__main__":
    unittest.main()
