#!/usr/bin/env python3

import atexit
import base64
import concurrent.futures
import errno
import fcntl
import hashlib
import multiprocessing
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


_PYTHON3_SHIM_ENV = "_KONTEXT_TEST_PYTHON3_SHIM_DIR"


def _expose_running_interpreter_as_python3():
    """Resolve child-script python3 calls to this interpreter, skipping PATH shims."""
    existing = os.environ.get(_PYTHON3_SHIM_ENV)
    if existing and os.path.islink(os.path.join(existing, "python3")):
        return
    bin_dir = tempfile.mkdtemp(prefix="kontext-python3-")
    os.symlink(sys.executable, os.path.join(bin_dir, "python3"))
    atexit.register(shutil.rmtree, bin_dir, ignore_errors=True)
    os.environ[_PYTHON3_SHIM_ENV] = bin_dir
    os.environ["PATH"] = os.pathsep.join([bin_dir, os.environ.get("PATH", "")])


_expose_running_interpreter_as_python3()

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

SPARKLE_AUTOUPDATE_ENTITLEMENTS = {
    "com.apple.application-identifier": "org.sparkle-project.Sparkle.Autoupdate",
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

SPARKLE_FRAMEWORK = "Contents/Frameworks/Sparkle.framework"
EXTENSION = "Contents/PlugIns/KontextFinderSync.appex"
EXTENSION_EXECUTABLE = f"{EXTENSION}/Contents/MacOS/KontextFinderSync"

FAKE_LIPO_SCRIPT = '''#!/bin/sh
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
'''


def host_plist():
    return {
        "CFBundleShortVersionString": HOST_VERSION,
        "CFBundleVersion": HOST_VERSION,
        "SUFeedURL": CANONICAL_FEED_URL,
        "SUPublicEDKey": TEST_PUBLIC_KEY,
        "SUEnableAutomaticChecks": True,
        "SUAutomaticallyUpdate": False,
        "SUVerifyUpdateBeforeExtraction": True,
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
    }


def extension_plist():
    return {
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
    }


def sparkle_component_plist(identifier, executable, package_type):
    return {
        "CFBundleIdentifier": identifier,
        "CFBundleExecutable": executable,
        "CFBundlePackageType": package_type,
        "CFBundleShortVersionString": "1.0",
        "CFBundleVersion": "1",
    }


def write_plist(path, values):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(plistlib.dumps(values))


def update_plist(path, **changes):
    write_plist(path, plistlib.loads(path.read_bytes()) | changes)


def write_localizations(resources, owner):
    for language in ("ru", "en"):
        lproj = resources / f"{language}.lproj"
        lproj.mkdir(parents=True)
        (lproj / "Localizable.strings").write_text(LOCALIZATION_TABLES[(owner, language)])


def write_source_resources(root):
    host = root / "Sources/Kontext/Resources"
    extension = root / "Sources/KontextFinderSync/Resources"
    write_plist(host / "Kontext-Info.plist", host_plist())
    write_plist(extension / "KontextFinderSync-Info.plist", extension_plist())
    write_localizations(host, "host")
    write_localizations(extension, "extension")
    return host, extension


def write_executable(path, text):
    path.write_text(text)
    path.chmod(0o755)


def copy_executable(source, destination):
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, destination)
    destination.chmod(0o755)


def env_with_path(*directories, **extra):
    path = os.pathsep.join([*map(str, directories), os.environ["PATH"]])
    return dict(os.environ, PATH=path, **{key: str(value) for key, value in extra.items()})


def codesign(path, *options):
    result = subprocess.run(
        [
            "codesign", "--force", "--sign", "-", "--timestamp=none",
            *map(str, options), str(path),
        ],
        text=True, capture_output=True, timeout=30,
    )
    if result.returncode != 0:
        raise AssertionError(result.stdout + result.stderr)


class ReleaseScriptTests(unittest.TestCase):
    dmg_name = "Kontext-26.11.22.1.dmg"

    @classmethod
    def setUpClass(cls):
        fixtures = tempfile.TemporaryDirectory(prefix="kontext-shared-fixtures-")
        cls.addClassCleanup(fixtures.cleanup)
        cls.fixtures = Path(fixtures.name)
        cls.stub_binaries = {}
        cls.compile_stubs()
        cls.entitlements_path = cls.fixtures / "KontextFinderSync.entitlements"
        write_plist(cls.entitlements_path, ENTITLEMENTS)
        cls.autoupdate_entitlements_path = cls.fixtures / "Autoupdate.entitlements"
        write_plist(cls.autoupdate_entitlements_path, SPARKLE_AUTOUPDATE_ENTITLEMENTS)
        cls.baseline_app = cls.fixtures / "Kontext.app"
        cls.build_baseline_app()

    @classmethod
    def compile_stub(cls, name, source, *flags, arch="arm64"):
        binary = cls.fixtures / name
        subprocess.run(
            ["clang", "-arch", arch, "-x", "c", "-", *flags, "-o", str(binary)],
            input=source.encode(), check=True, capture_output=True, timeout=30,
        )
        cls.stub_binaries[name] = binary
        return binary

    @classmethod
    def compile_stubs(cls):
        empty_main = "int main(void) { return 0; }\n"
        host_source = (
            "extern void sparkle_stub(void);\n"
            "int main(void) { sparkle_stub(); return 0; }\n"
        )
        extension_source = (
            "extern int NSExtensionMain(void);\n"
            "int main(void) { return NSExtensionMain(); }\n"
        )
        frameworks_rpath = "-Wl,-rpath,@executable_path/../Frameworks"
        dynamic_lookup = "-Wl,-undefined,dynamic_lookup"

        cls.compile_stub("arm64", empty_main)
        cls.compile_stub("x86_64", empty_main, arch="x86_64")
        sparkle_dylib = cls.compile_stub(
            "libSparkleStub.dylib", "void sparkle_stub(void) {}\n",
            "-dynamiclib", "-install_name", "@rpath/Sparkle.framework/Versions/B/Sparkle",
        )
        link_sparkle = ("-x", "none", str(sparkle_dylib))
        cls.compile_stub("host", host_source, *link_sparkle, frameworks_rpath)
        cls.compile_stub("host-no-rpath", host_source, *link_sparkle)
        cls.compile_stub("host-no-sparkle", empty_main, frameworks_rpath)
        cls.compile_stub("appex", extension_source, dynamic_lookup)
        cls.compile_stub(
            "appex-with-sparkle",
            "extern int NSExtensionMain(void);\n"
            "extern void sparkle_stub(void);\n"
            "int main(void) { sparkle_stub(); return NSExtensionMain(); }\n",
            *link_sparkle, dynamic_lookup,
        )
        cls.compile_stub(
            "appex-with-rpath", extension_source, frameworks_rpath, dynamic_lookup
        )
        cls.compile_stub(
            "appex-with-system-rpath", extension_source,
            "-Wl,-rpath,/usr/lib/swift", dynamic_lookup,
        )
        cls.compile_stub(
            "appex-with-applescript",
            "extern int NSExtensionMain(void);\n"
            'extern void *applescript_cls __asm("_OBJC_CLASS_$_NSAppleScript");\n'
            "int main(void) { return applescript_cls ? NSExtensionMain() : 0; }\n",
            dynamic_lookup,
        )

    @classmethod
    def make_sparkle_framework(cls, framework, universal=False):
        version = framework / "Versions/B"
        arm64 = cls.stub_binaries["arm64"]
        for name in ("Downloader", "Installer"):
            contents = version / f"XPCServices/{name}.xpc/Contents"
            copy_executable(arm64, contents / "MacOS" / name)
            write_plist(
                contents / "Info.plist",
                sparkle_component_plist(f"fixture.Sparkle.{name}", name, "XPC!"),
            )
        updater = version / "Updater.app/Contents"
        copy_executable(arm64, updater / "MacOS/Updater")
        write_plist(
            updater / "Info.plist",
            sparkle_component_plist("fixture.Sparkle.Updater", "Updater", "APPL"),
        )
        copy_executable(arm64, version / "Autoupdate")
        copy_executable(arm64, version / "Sparkle")
        if universal:
            subprocess.run(
                [
                    "lipo", "-create", str(arm64), str(cls.stub_binaries["x86_64"]),
                    "-output", str(version / "Sparkle"),
                ],
                check=True, capture_output=True, timeout=10,
            )
        write_plist(
            version / "Resources/Info.plist",
            sparkle_component_plist("fixture.Sparkle", "Sparkle", "FMWK"),
        )
        (framework / "Versions/Current").symlink_to("B")
        for name in ("Sparkle", "Resources", "Autoupdate", "Updater.app"):
            (framework / name).symlink_to(f"Versions/Current/{name}")

    @classmethod
    def build_baseline_app(cls):
        app = cls.baseline_app
        contents = app / "Contents"
        copy_executable(cls.stub_binaries["host"], contents / "MacOS/Kontext")
        write_plist(contents / "Info.plist", host_plist())
        write_localizations(contents / "Resources", "host")
        (contents / "Resources/Kontext.icns").write_bytes(b"fixture icon\n")

        copy_executable(cls.stub_binaries["appex"], app / EXTENSION_EXECUTABLE)
        write_plist(app / EXTENSION / "Contents/Info.plist", extension_plist())
        write_localizations(app / EXTENSION / "Contents/Resources", "extension")

        framework = app / SPARKLE_FRAMEWORK
        cls.make_sparkle_framework(framework)
        for helper in (
            "XPCServices/Downloader.xpc", "XPCServices/Installer.xpc",
            "Updater.app",
        ):
            codesign(framework / "Versions/B" / helper, "--options", "runtime")
        codesign(
            framework / "Versions/B/Autoupdate", "--options", "runtime",
            "--entitlements", cls.autoupdate_entitlements_path,
        )
        codesign(framework)
        cls.sign_extension(app)
        codesign(app)

    @classmethod
    def sign_extension(cls, app, entitlements_path=None):
        codesign(
            app / EXTENSION, "--entitlements", entitlements_path or cls.entitlements_path
        )

    def resign(self, app, modified):
        """Re-sign only the layers enclosing the modified bundle-relative path."""
        if modified.startswith(SPARKLE_FRAMEWORK):
            codesign(app / SPARKLE_FRAMEWORK)
        elif modified.startswith(EXTENSION):
            self.sign_extension(app)
        codesign(app)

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
        resources, extension_resources = write_source_resources(self.root)
        self.info_plist = resources / "Kontext-Info.plist"
        self.extension_info_plist = extension_resources / "KontextFinderSync-Info.plist"
        write_plist(extension_resources / "KontextFinderSync.entitlements", ENTITLEMENTS)
        self.tools = self.root / ".build/artifacts/sparkle/Sparkle/bin"
        self.tools.mkdir(parents=True)
        write_executable(self.tools / "sign_update", f'''#!/bin/zsh
[[ "$1" == --verify && "$3" == '{TEST_SIGNATURE}' && "$(<"$2")" == '{TEST_MESSAGE}' ]]
''')

    def stub_nested_test_runner(self):
        write_executable(
            self.scripts / "test-release-scripts.py", "#!/usr/bin/env python3\n"
        )

    def stub_signature_verifier(self):
        """Accept every signature so non-crypto cases skip compiling CryptoKit code."""
        fake_bin = self.root / "fake-swift-bin"
        fake_bin.mkdir(exist_ok=True)
        write_executable(fake_bin / "swift", "#!/bin/sh\nexit 0\n")
        return env_with_path(fake_bin)

    def git(self, *arguments):
        subprocess.run(
            [
                "git", "-C", str(self.root),
                "-c", "user.name=t", "-c", "user.email=t@example.invalid", *arguments,
            ],
            check=True, capture_output=True,
        )

    def run_script(self, name, *arguments, env=None):
        return subprocess.run(
            ["/bin/zsh", str(self.scripts / name), *map(str, arguments)],
            cwd=self.root, env=env, text=True, capture_output=True, timeout=20,
        )

    def clone_baseline_app(self, app):
        shutil.copytree(self.baseline_app, app, symlinks=True)
        for source, packaged in (
            (self.extension_info_plist, f"{EXTENSION}/Contents/Info.plist"),
            (self.info_plist, "Contents/Info.plist"),
        ):
            if source.read_bytes() != (app / packaged).read_bytes():
                shutil.copyfile(source, app / packaged)
                self.resign(app, packaged)
        return app

    def new_bundle(self, name="Kontext"):
        return self.clone_baseline_app(self.root / "bundles" / f"{name}.app")

    def run_static_smoke(self, app, env=None):
        run_env = dict(os.environ if env is None else env, KONTEXT_SMOKE_STATIC_ONLY="1")
        return self.run_script("smoke-test-app.sh", app, env=run_env)

    def assert_static_smoke_fails(self, app, *messages, env=None):
        result = self.run_static_smoke(app, env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("Static checks passed", result.stdout)
        for message in messages:
            self.assertIn(message, result.stderr)

    def update_info(self, app, **changes):
        update_plist(app / "Contents/Info.plist", **changes)
        self.resign(app, "Contents/Info.plist")

    def update_extension_info(self, app, **changes):
        info = f"{EXTENSION}/Contents/Info.plist"
        update_plist(app / info, **changes)
        self.resign(app, info)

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

    def make_artifacts(self, directory):
        directory.mkdir(parents=True, exist_ok=True)
        (directory / self.dmg_name).write_text(TEST_MESSAGE)
        self.write_appcast(directory, self.appcast_xml(directory))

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

    def assert_verification_fails_in_modes(
        self, mutate, reason, modes=("local", "downloaded"), hidden=None, env=None
    ):
        for mode, directory, arguments in self.artifact_modes():
            if mode not in modes:
                continue
            with self.subTest(mode=mode):
                if mutate:
                    mutate(directory)
                result = self.run_script(
                    "verify-release-artifacts.sh", *arguments, env=env
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(reason, result.stderr)
                if hidden is not None:
                    self.assertNotIn(hidden, result.stdout + result.stderr)

    def prepare_release_check_repo(self, swift_script="#!/bin/sh\nexit 0\n",
                                   write_changelog=True):
        self.git("init", "-q")
        if write_changelog:
            (self.root / "CHANGELOG.md").write_text(
                "## 26.11.22.1 — 2026-11-22\n\nFixture notes.\n"
            )
        fake_bin = self.root / "bin"
        fake_bin.mkdir(exist_ok=True)
        write_executable(fake_bin / "swift", swift_script)
        for name in (
            "package-app.sh", "smoke-test-app.sh", "build-release-artifacts.sh",
        ):
            write_executable(self.scripts / name, "#!/bin/sh\nexit 0\n")
        return fake_bin

    def test_secret_scan_reports_files_without_disclosing_matching_text(self):
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n'
        )
        candidate = self.root / "candidate.txt"
        candidate.write_text("")
        self.git("add", "candidate.txt")
        env = env_with_path(fake_bin, BUILD_MARKER=build_marker)
        for marker in (
            "sk-" + "A" * 24,
            "sk-proj-" + "A" * 24,
            "sk-ant-" + "B" * 24,
            "ghp_" + "B" * 24,
            "gho_" + "D" * 24,
            "github_pat_" + "C" * 24,
            "AKIA" + "0123456789ABCDEF",
            "xoxb-" + "1234567890-abcdef",
            "AIza" + "0" * 35,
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
        write_executable(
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
        env = env_with_path(fake_bin, BUILD_MARKER=build_marker)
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
        env = env_with_path(fake_bin, BUILD_MARKER=build_marker)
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
                self.git("add", rel_path)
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
        env = env_with_path(fake_bin, BUILD_MARKER=build_marker)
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
        env = env_with_path(fake_bin, BUILD_MARKER=build_marker)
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
        self.git("add", "Tests/SampleTests.swift")

        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

    def test_release_script_test_failure_blocks_continuation(self):
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n'
        )
        write_executable(
            self.scripts / "test-release-scripts.py",
            "#!/usr/bin/env python3\nimport sys\nsys.exit(7)\n",
        )
        result = self.run_script(
            "release-checks.sh", env=env_with_path(fake_bin, BUILD_MARKER=build_marker)
        )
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
        result = self.run_script("release-checks.sh", env=env_with_path(fake_bin))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(counter.read_text().splitlines(), ["run"])

    def test_release_checks_forces_full_smoke_test_even_when_static_only_is_inherited(self):
        fake_bin = self.prepare_release_check_repo()
        smoke_env_log = self.root / "smoke-static-only.txt"
        artifacts_marker = self.root / "artifacts-ran"
        write_executable(
            self.scripts / "smoke-test-app.sh",
            "#!/bin/sh\n"
            "printf '%s\\n' \"${KONTEXT_SMOKE_STATIC_ONLY-<unset>}\" > \"$SMOKE_ENV_LOG\"\n"
            "if [ \"${SMOKE_SHOULD_FAIL:-0}\" = \"1\" ]; then\n"
            "  echo 'full smoke test failed' >&2\n"
            "  exit 1\n"
            "fi\n"
            "exit 0\n",
        )
        write_executable(
            self.scripts / "build-release-artifacts.sh",
            "#!/bin/sh\ntouch \"$ARTIFACTS_MARKER\"\nexit 0\n",
        )
        env = env_with_path(
            fake_bin,
            KONTEXT_SMOKE_STATIC_ONLY="1",
            SMOKE_ENV_LOG=smoke_env_log,
            ARTIFACTS_MARKER=artifacts_marker,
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

    def test_release_checks_guards_only_runs_static_guards_and_rejects_unknown_flags(self):
        nested_marker = self.root / "nested-tests-ran"
        build_marker = self.root / "build-ran"
        package_marker = self.root / "package-ran"
        smoke_marker = self.root / "smoke-ran"
        artifacts_marker = self.root / "artifacts-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n'
        )
        write_executable(
            self.scripts / "test-release-scripts.py",
            f"#!/usr/bin/env python3\nfrom pathlib import Path\nPath({str(nested_marker)!r}).touch()\n",
        )
        write_executable(
            self.scripts / "package-app.sh",
            f"#!/bin/sh\ntouch '{package_marker}'\nexit 0\n",
        )
        write_executable(
            self.scripts / "smoke-test-app.sh",
            f"#!/bin/sh\ntouch '{smoke_marker}'\nexit 0\n",
        )
        write_executable(
            self.scripts / "build-release-artifacts.sh",
            f"#!/bin/sh\ntouch '{artifacts_marker}'\nexit 0\n",
        )
        # Tag the current version so full release-checks.sh would fail monotonicity.
        self.git("add", ".")
        self.git("commit", "-q", "-m", "fixture")
        self.git("tag", f"v{HOST_VERSION}")

        env = env_with_path(fake_bin, BUILD_MARKER=build_marker)
        all_markers = (
            nested_marker, build_marker, package_marker, smoke_marker, artifacts_marker
        )

        result = self.run_script("release-checks.sh", "--guards-only", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Static release guards passed", result.stdout)
        for marker in all_markers:
            self.assertFalse(marker.exists(), f"{marker.name} must not run under --guards-only")

        unknown = self.run_script("release-checks.sh", "--unknown-flag", env=env)
        self.assertNotEqual(unknown.returncode, 0)
        self.assertIn("Unknown option: --unknown-flag", unknown.stderr)
        for marker in all_markers:
            self.assertFalse(marker.exists())

    def test_run_with_timeout_succeeds_and_terminates_hung_process_group(self):
        fast = subprocess.run(
            [
                "/bin/zsh", "-c",
                "source scripts/release-metadata.sh; run_with_timeout 5 'fast check' /bin/sh -c 'printf ok'",
            ],
            cwd=self.root, text=True, capture_output=True, timeout=20,
        )
        self.assertEqual(fast.returncode, 0, fast.stdout + fast.stderr)
        self.assertEqual(fast.stdout, "ok")

        invalid = subprocess.run(
            [
                "/bin/zsh", "-c",
                "source scripts/release-metadata.sh; run_with_timeout 0 'invalid check' /usr/bin/true",
            ],
            cwd=self.root, text=True, capture_output=True, timeout=20,
        )
        self.assertNotEqual(invalid.returncode, 0)
        self.assertIn("positive integer", invalid.stderr)

        pids_file = self.root / "hung-pids.txt"
        hung_helper = self.root / "hung-helper.sh"
        write_executable(
            hung_helper,
            "#!/bin/sh\n"
            "/bin/sleep 30 &\n"
            "child=$!\n"
            f"printf '%s %s\\n' \"$$\" \"$child\" > '{pids_file}'\n"
            "wait \"$child\"\n",
        )
        started = time.monotonic()
        timed_out = subprocess.run(
            [
                "/bin/zsh", "-c",
                f"source scripts/release-metadata.sh; run_with_timeout 1 'hung helper' '{hung_helper}'",
            ],
            cwd=self.root, text=True, capture_output=True, timeout=20,
        )
        elapsed = time.monotonic() - started
        self.assertEqual(timed_out.returncode, 124, timed_out.stdout + timed_out.stderr)
        self.assertIn("Timed out waiting for hung helper after 1s", timed_out.stderr)
        self.assertIn("Keychain", timed_out.stderr)
        self.assertLess(elapsed, 15.0)

        parent_pid, child_pid = map(int, pids_file.read_text().split())
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline:
            alive = []
            for pid in (parent_pid, child_pid):
                probe = subprocess.run(
                    ["/bin/ps", "-p", str(pid), "-o", "stat="],
                    text=True, capture_output=True,
                )
                state = probe.stdout.strip()
                if probe.returncode == 0 and state and not state.startswith("Z"):
                    alive.append(pid)
            if not alive:
                break
            time.sleep(0.05)
        self.assertEqual(alive, [], f"Timed-out process group members still alive: {alive}")

    def write_sigterm_ignoring_helper(self):
        helper = self.root / "sigterm-ignoring-helper.py"
        write_executable(
            helper,
            "#!/usr/bin/env python3\n"
            "import os\n"
            "import signal\n"
            "import subprocess\n"
            "import sys\n"
            "import time\n"
            "\n"
            "ready_file = sys.argv[1]\n"
            "term_file = sys.argv[2]\n"
            "\n"
            "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
            "grandchild = subprocess.Popen(['/bin/sleep', '30'])\n"
            "\n"
            "def on_term(_signum, _frame):\n"
            "    tmp = term_file + '.tmp'\n"
            "    with open(tmp, 'w') as stream:\n"
            "        stream.write('term\\n')\n"
            "    os.replace(tmp, term_file)\n"
            "\n"
            "signal.signal(signal.SIGTERM, on_term)\n"
            "\n"
            "tmp = ready_file + '.tmp'\n"
            "with open(tmp, 'w') as stream:\n"
            "    stream.write(f'{os.getpid()} {grandchild.pid} {os.getppid()}\\n')\n"
            "os.replace(tmp, ready_file)\n"
            "\n"
            "while True:\n"
            "    time.sleep(0.05)\n",
        )
        return helper

    def wait_for_file(self, path, timeout=5.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if path.exists():
                return
            time.sleep(0.02)
        self.fail(f"Timed out waiting for {path}")

    def assert_process_group_dead(self, pgid, *pids, timeout=2.0):
        deadline = time.monotonic() + timeout
        while True:
            pgid_dead = False
            try:
                os.killpg(pgid, 0)
            except ProcessLookupError as exc:
                self.assertEqual(exc.errno, errno.ESRCH)
                pgid_dead = True

            pids_dead = True
            for pid in pids:
                try:
                    os.kill(pid, 0)
                    pids_dead = False
                except ProcessLookupError as exc:
                    self.assertEqual(exc.errno, errno.ESRCH)

            if pgid_dead and pids_dead:
                return
            if time.monotonic() >= deadline:
                self.fail(
                    f"Process group {pgid} or members {pids} still alive "
                    f"(pgid_dead={pgid_dead}, pids_dead={pids_dead})"
                )
            time.sleep(0.02)

    def test_run_with_timeout_sigint_during_grace_wait_kills_sigterm_ignoring_group(self):
        helper = self.write_sigterm_ignoring_helper()
        ready_file = self.root / "sigint-ready.txt"
        term_file = self.root / "sigint-term.txt"
        wrapper = subprocess.Popen(
            [
                "/bin/zsh", "-c",
                f"source scripts/release-metadata.sh; "
                f"run_with_timeout 30 'sigint grace' '{helper}' '{ready_file}' '{term_file}'",
            ],
            cwd=self.root, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        child_pgid = None
        grandchild_pid = None
        try:
            self.wait_for_file(ready_file)
            child_pgid, grandchild_pid, wrapper_pid = map(
                int, ready_file.read_text().split()
            )
            os.kill(wrapper_pid, signal.SIGINT)
            self.wait_for_file(term_file)
            # Deliver repeated SIGINTs during terminate_group()'s 2s grace wait.
            os.kill(wrapper_pid, signal.SIGINT)
            time.sleep(0.1)
            os.kill(wrapper_pid, signal.SIGINT)
            stdout, stderr = wrapper.communicate(timeout=10)
            self.assertEqual(wrapper.returncode, 130, stdout + stderr)
            self.assertNotIn("Traceback", stderr)
            self.assert_process_group_dead(child_pgid, grandchild_pid)
        finally:
            if child_pgid is not None:
                try:
                    os.killpg(child_pgid, signal.SIGKILL)
                except OSError:
                    pass
            if grandchild_pid is not None:
                try:
                    os.kill(grandchild_pid, signal.SIGKILL)
                except OSError:
                    pass
            if wrapper.poll() is None:
                wrapper.kill()
                wrapper.wait(timeout=5)
            for stream in (wrapper.stdout, wrapper.stderr):
                if stream is not None:
                    stream.close()

    def test_run_with_timeout_sigterm_kills_sigterm_ignoring_group(self):
        helper = self.write_sigterm_ignoring_helper()
        ready_file = self.root / "sigterm-ready.txt"
        term_file = self.root / "sigterm-term.txt"
        wrapper = subprocess.Popen(
            [
                "/bin/zsh", "-c",
                f"source scripts/release-metadata.sh; "
                f"run_with_timeout 30 'sigterm cleanup' '{helper}' '{ready_file}' '{term_file}'",
            ],
            cwd=self.root, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        child_pgid = None
        grandchild_pid = None
        try:
            self.wait_for_file(ready_file)
            child_pgid, grandchild_pid, wrapper_pid = map(
                int, ready_file.read_text().split()
            )
            os.kill(wrapper_pid, signal.SIGTERM)
            self.wait_for_file(term_file)
            # A follow-up SIGINT during SIGTERM cleanup must not interrupt SIGKILL.
            os.kill(wrapper_pid, signal.SIGINT)
            stdout, stderr = wrapper.communicate(timeout=10)
            self.assertEqual(wrapper.returncode, 143, stdout + stderr)
            self.assertNotIn("Traceback", stderr)
            self.assert_process_group_dead(child_pgid, grandchild_pid)
        finally:
            if child_pgid is not None:
                try:
                    os.killpg(child_pgid, signal.SIGKILL)
                except OSError:
                    pass
            if grandchild_pid is not None:
                try:
                    os.kill(grandchild_pid, signal.SIGKILL)
                except OSError:
                    pass
            if wrapper.poll() is None:
                wrapper.kill()
                wrapper.wait(timeout=5)
            for stream in (wrapper.stdout, wrapper.stderr):
                if stream is not None:
                    stream.close()

    def test_run_with_timeout_sigint_during_timeout_grace_wait_preserves_124(self):
        helper = self.write_sigterm_ignoring_helper()
        ready_file = self.root / "timeout-grace-ready.txt"
        term_file = self.root / "timeout-grace-term.txt"
        wrapper = subprocess.Popen(
            [
                "/bin/zsh", "-c",
                f"source scripts/release-metadata.sh; "
                f"run_with_timeout 1 'timeout grace' '{helper}' '{ready_file}' '{term_file}'",
            ],
            cwd=self.root, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        child_pgid = None
        grandchild_pid = None
        try:
            self.wait_for_file(ready_file)
            child_pgid, grandchild_pid, wrapper_pid = map(
                int, ready_file.read_text().split()
            )
            self.wait_for_file(term_file)
            os.kill(wrapper_pid, signal.SIGINT)
            os.kill(wrapper_pid, signal.SIGTERM)
            stdout, stderr = wrapper.communicate(timeout=10)
            self.assertEqual(wrapper.returncode, 124, stdout + stderr)
            self.assertIn("Timed out waiting for timeout grace after 1s", stderr)
            self.assertNotIn("Traceback", stderr)
            self.assert_process_group_dead(child_pgid, grandchild_pid)
        finally:
            if child_pgid is not None:
                try:
                    os.killpg(child_pgid, signal.SIGKILL)
                except OSError:
                    pass
            if grandchild_pid is not None:
                try:
                    os.kill(grandchild_pid, signal.SIGKILL)
                except OSError:
                    pass
            if wrapper.poll() is None:
                wrapper.kill()
                wrapper.wait(timeout=5)
            for stream in (wrapper.stdout, wrapper.stderr):
                if stream is not None:
                    stream.close()

    def test_sparkle_keychain_helpers_respect_timeout_env(self):
        self.git("init", "-q")
        (self.root / "CHANGELOG.md").write_text(
            "## 26.11.22.1 — 2026-11-22\n\nFixture notes.\n"
        )
        write_executable(self.scripts / "make-dmg.sh", '''#!/bin/zsh
source "${0:A:h}/release-metadata.sh"
print -r -- fixture-disk-image > "$dmg_path"
''')
        write_executable(
            self.tools / "generate_appcast",
            "#!/bin/sh\n/bin/sleep 30\n",
        )
        build_timeout = self.run_script(
            "build-release-artifacts.sh",
            env=dict(os.environ, KONTEXT_KEYCHAIN_TIMEOUT_SECONDS="1"),
        )
        self.assertEqual(build_timeout.returncode, 124, build_timeout.stdout + build_timeout.stderr)
        self.assertIn("Timed out waiting for Sparkle generate_appcast after 1s", build_timeout.stderr)

        artifacts = self.root / "dist/release"
        self.make_artifacts(artifacts)
        (artifacts / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        write_executable(
            self.tools / "sign_update",
            "#!/bin/sh\n/bin/sleep 30\n",
        )
        verify_timeout = self.run_script(
            "verify-release-artifacts.sh",
            env=dict(os.environ, KONTEXT_KEYCHAIN_TIMEOUT_SECONDS="1"),
        )
        self.assertEqual(verify_timeout.returncode, 124, verify_timeout.stdout + verify_timeout.stderr)
        self.assertIn("Timed out waiting for Sparkle sign_update --verify after 1s", verify_timeout.stderr)

    def check_version(self, short, canonical, heading,
                      extension_short=None, extension_canonical=None):
        extension_short = short if extension_short is None else extension_short
        extension_canonical = (
            canonical if extension_canonical is None else extension_canonical
        )
        update_plist(
            self.info_plist, CFBundleShortVersionString=short, CFBundleVersion=canonical
        )
        update_plist(
            self.extension_info_plist,
            CFBundleShortVersionString=extension_short,
            CFBundleVersion=extension_canonical,
        )
        (self.root / "CHANGELOG.md").write_text(heading + "\n\nFixture notes.\n")
        return self.run_release_checks()

    def run_release_checks(self):
        fake_bin = self.prepare_release_check_repo(write_changelog=False)
        return self.run_script("release-checks.sh", env=env_with_path(fake_bin))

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

    def test_extract_release_notes_ignores_headings_in_fenced_code_blocks_and_comments(self):
        def run_extract():
            return subprocess.run(
                [
                    "/bin/zsh", "-c",
                    "source scripts/release-metadata.sh; extract_release_notes",
                ],
                cwd=self.root, text=True, capture_output=True, timeout=20,
            )

        rich_body = (
            "\n"
            "- Intro bullet.\n"
            "\n"
            "  ```markdown\n"
            "## 26.11.21.1 — 2026-11-21\n"
            "<!-- unclosed comment inside backtick fence\n"
            "  ```  \n"
            "\n"
            "````markdown\n"
            "```\n"
            "## 26.11.21.1 — 2026-11-21\n"
            "~~~not a closing fence\n"
            "````\n"
            "\n"
            "~~~\n"
            "## 26.11.21.1 — 2026-11-21\n"
            "~~~\n"
            "\n"
            "   ~~~~markdown\n"
            "~~~\n"
            "~~~~still-info\n"
            "## 26.11.21.1 — 2026-11-21\n"
            "  ~~~~~ \t\n"
            "\n"
            "<!--\n"
            "## 26.11.21.1 — 2026-11-21\n"
            "```\n"
            "- Hidden note inside multiline comment.\n"
            "-->\n"
            "\n"
            "- Inline ```not-a-fence``` still works.\n"
            "- Trailing bullet after comments and fences."
        )
        (self.root / "CHANGELOG.md").write_text(
            "## Unreleased\n\n"
            "```markdown\n"
            "## 26.11.22.1 — 2026-11-22\n"
            "- Fake fenced release notes.\n"
            "```\n\n"
            "~~~\n"
            "## 26.11.22.1 — 2026-11-22\n"
            "- Fake tilde-fenced release notes.\n"
            "~~~\n\n"
            "<!--\n"
            "## 26.11.22.1 — 2026-11-22\n"
            "- Fake commented release notes.\n"
            "-->\n\n"
            f"## 26.11.22.1 — 2026-11-22\n{rich_body}\n\n"
            "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n"
        )
        result = run_extract()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout, rich_body + "\n")
        self.assertNotIn("Older note.", result.stdout)
        self.assertNotIn("Fake fenced release notes.", result.stdout)

        # Four leading spaces start an indented code block, not a CommonMark fence.
        indented_body = "\n    ```\n- Still regular text."
        (self.root / "CHANGELOG.md").write_text(
            f"## 26.11.22.1 — 2026-11-22\n{indented_body}\n\n"
            "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n"
        )
        result = run_extract()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout, indented_body + "\n")
        self.assertNotIn("Older note.", result.stdout)

        missing_cases = (
            (
                "only-in-backtick-fence",
                "## Unreleased\n\n"
                "```markdown\n"
                "## 26.11.22.1 — 2026-11-22\n\n- Fenced only.\n"
                "```\n",
            ),
            (
                "only-in-tilde-fence",
                "## Unreleased\n\n"
                "~~~~markdown\n"
                "## 26.11.22.1 — 2026-11-22\n\n- Tilde fenced only.\n"
                "~~~~\n",
            ),
            (
                "only-in-multiline-comment",
                "## Unreleased\n\n"
                "<!--\n"
                "## 26.11.22.1 — 2026-11-22\n\n- Commented only.\n"
                "-->\n",
            ),
        )
        for name, changelog in missing_cases:
            with self.subTest(missing=name):
                (self.root / "CHANGELOG.md").write_text(changelog)
                result = run_extract()
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")
                self.assertIn("has no section", result.stderr)

        # A section containing only a multiline HTML comment with a fake heading is still empty.
        (self.root / "CHANGELOG.md").write_text(
            "## 26.11.22.1 — 2026-11-22\n\n"
            "<!--\n"
            "## 26.11.21.1 — 2026-11-21\n"
            "- Hidden bullet.\n"
            "-->\n\n"
            "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n"
        )
        result = run_extract()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.assertIn("empty", result.stderr)

        # Real duplicate headings outside fences/comments are still rejected.
        (self.root / "CHANGELOG.md").write_text(
            "## 26.11.22.1 — 2026-11-22\n\n- First.\n\n"
            "## 26.11.22.1 — 2026-11-22\n\n- Second.\n"
        )
        result = run_extract()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.assertIn("duplicate sections", result.stderr)

        # Inline `<!--` mentions (before and inside the target section) must not open
        # a block-level comment, suppress subsequent headings, or drop substantive bullets.
        inline_opener_body = "\n- Documented `<!--` opener handling."
        (self.root / "CHANGELOG.md").write_text(
            "## Unreleased\n\n"
            "- Documented `<!--` opener before the target section.\n\n"
            f"## 26.11.22.1 — 2026-11-22\n{inline_opener_body}\n\n"
            "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n"
        )
        result = run_extract()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout, inline_opener_body + "\n")
        self.assertNotIn("Older note.", result.stdout)
        self.assertNotIn("before the target section", result.stdout)

        # Only 0-3 leading spaces open a CommonMark HTML comment block; 4 spaces do not.
        indented_comment_body = "\n    <!-- indented code block, not a comment block"
        (self.root / "CHANGELOG.md").write_text(
            "## Unreleased\n\n"
            "    <!-- indented opener in earlier section\n\n"
            "   <!--\n"
            "## 26.11.22.1 — 2026-11-22\n"
            "- Suppressed by 3-space HTML comment block.\n"
            "-->\n\n"
            f"## 26.11.22.1 — 2026-11-22\n{indented_comment_body}\n\n"
            "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n"
        )
        result = run_extract()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout, indented_comment_body + "\n")
        self.assertNotIn("Older note.", result.stdout)
        self.assertNotIn("Suppressed", result.stdout)

    def test_build_release_artifacts_rejects_bad_changelog_before_touching_artifacts(self):
        self.git("init", "-q")
        write_executable(self.tools / "generate_appcast", '''#!/bin/zsh
print '<appcast/>' > "${@: -1}/appcast.xml"
''')
        write_executable(self.scripts / "make-dmg.sh", '''#!/bin/zsh
source "${0:A:h}/release-metadata.sh"
print -r -- fixture-disk-image > "$dmg_path"
''')
        write_executable(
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
                "empty",
                "## 26.11.22.1 — 2026-11-22\n\n"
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
        write_executable(
            self.tools / "generate_appcast", "#!/bin/sh\nexit 0\n"
        )
        write_executable(
            self.scripts / "verify-release-artifacts.sh", "#!/bin/sh\nexit 0\n"
        )
        update_plist(self.extension_info_plist, CFBundleVersion="26.11.22.2")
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
        dist_app = self.root / "dist/Kontext.app"
        if dist_app.exists():
            shutil.rmtree(dist_app)
        return self.clone_baseline_app(dist_app)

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
        write_executable(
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
        write_executable(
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
        env = env_with_path(fake_bin)

        result = self.run_script("make-dmg.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Application bundle is missing", result.stderr)
        self.assertFalse(hdiutil_marker.exists())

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

        dist_app = self.install_dist_app()
        (dist_app / "Contents/Resources/Unexpected.txt").write_text("stale\n")
        self.resign(dist_app, "Contents/Resources/Unexpected.txt")
        result = self.run_script("make-dmg.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Host Contents/Resources", result.stderr)
        self.assertFalse(hdiutil_marker.exists())

        self.install_dist_app()
        result = self.run_script("make-dmg.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(hdiutil_marker.exists())
        self.assertEqual(
            (self.root / "dist/release" / self.dmg_name).read_text(), TEST_MESSAGE
        )

    def test_make_dmg_cleans_up_staging_dir_on_sigterm(self):
        self.install_dist_app()
        ready = self.root / "dmg-ready"
        dmg_tmp = self.root / "dmg-tmp"
        dmg_tmp.mkdir()
        fake_bin = self.root / "dmg-term-bin"
        fake_bin.mkdir()
        write_executable(
            fake_bin / "hdiutil",
            f'''#!/bin/zsh
if [[ "$1" == "create" ]]; then
  : > '{ready}'
  exec sleep 30
fi
exit 1
''',
        )
        env = env_with_path(fake_bin, TMPDIR=dmg_tmp)
        proc = subprocess.Popen(
            ["/bin/zsh", str(self.scripts / "make-dmg.sh")],
            cwd=self.root,
            env=env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            start_new_session=True,
        )
        try:
            deadline = time.monotonic() + 10
            while not ready.exists() and proc.poll() is None and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertTrue(ready.exists(), "hdiutil create stub did not start")
            self.assertEqual(len(list(dmg_tmp.glob("kontext-dmg.*"))), 1)
            os.killpg(proc.pid, signal.SIGTERM)
            _, stderr = proc.communicate(timeout=10)
        finally:
            if proc.poll() is None:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.communicate(timeout=5)
        self.assertEqual(proc.returncode, 143, stderr)
        self.assertEqual(list(dmg_tmp.glob("kontext-dmg.*")), [])

    def test_package_app_cleans_up_staging_dir_on_sigterm(self):
        _, fake_bin = self.prepare_package_fixture()
        prev_app = self.install_dist_app()
        before = self.snapshot_directory_hashes(prev_app)
        ready = self.root / "package-ready"
        pkg_tmp = self.root / "package-tmp"
        pkg_tmp.mkdir()
        write_executable(
            fake_bin / "ditto",
            f'''#!/bin/zsh
: > '{ready}'
exec sleep 30
''',
        )
        env = env_with_path(fake_bin, TMPDIR=pkg_tmp)
        proc = subprocess.Popen(
            ["/bin/zsh", str(self.scripts / "package-app.sh")],
            cwd=self.root,
            env=env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            start_new_session=True,
        )
        try:
            deadline = time.monotonic() + 10
            while not ready.exists() and proc.poll() is None and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertTrue(ready.exists(), "ditto stub did not start")
            dist_dir = self.root / "dist"
            self.assertEqual(len(list(dist_dir.glob(".kontext-package.*"))), 1)
            os.killpg(proc.pid, signal.SIGTERM)
            _, stderr = proc.communicate(timeout=10)
        finally:
            if proc.poll() is None:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.communicate(timeout=5)
        self.assertEqual(proc.returncode, 143, stderr)
        self.assertEqual([entry.name for entry in (self.root / "dist").iterdir()], ["Kontext.app"])
        self.assertEqual(self.snapshot_directory_hashes(prev_app), before)
        self.assertEqual(list(pkg_tmp.glob("kontext-package.*")), [])

    def test_package_app_atomic_swap_restores_previous_and_cleans_up(self):
        _, fake_bin = self.prepare_package_fixture()
        prev_app = self.install_dist_app()
        marker = prev_app / "Contents/Resources/previous-marker.txt"
        marker.write_text("previous-bundle\n")
        before = self.snapshot_directory_hashes(prev_app)

        swap_bin = self.root / "package-swap-fail-bin"
        swap_bin.mkdir()
        write_executable(
            swap_bin / "mv",
            '''#!/bin/zsh
if [[ "$1" == *".kontext-package."* && "$2" == *"/dist/Kontext.app" ]]; then
  exit 1
fi
exec /bin/mv "$@"
''',
        )
        failed = self.run_script("package-app.sh", env=env_with_path(swap_bin, fake_bin))
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("restored previous bundle", failed.stderr)
        self.assertEqual(self.snapshot_directory_hashes(prev_app), before)
        self.assertEqual([entry.name for entry in (self.root / "dist").iterdir()], ["Kontext.app"])

        succeeded = self.run_script("package-app.sh", env=env_with_path(fake_bin))
        self.assertEqual(succeeded.returncode, 0, succeeded.stdout + succeeded.stderr)
        self.assertFalse(marker.exists())
        self.assertEqual([entry.name for entry in (self.root / "dist").iterdir()], ["Kontext.app"])

    def test_package_app_replaces_broken_symlink_and_restores_on_failure(self):
        _, fake_bin = self.prepare_package_fixture()
        dist_dir = self.root / "dist"
        dist_dir.mkdir(parents=True, exist_ok=True)
        app_path = dist_dir / "Kontext.app"
        dangling_target = self.root / "missing-app-target"
        app_path.symlink_to(dangling_target)

        swap_bin = self.root / "package-symlink-swap-fail-bin"
        swap_bin.mkdir()
        write_executable(
            swap_bin / "mv",
            '''#!/bin/zsh
if [[ "$1" == *".kontext-package."* && "$2" == *"/dist/Kontext.app" ]]; then
  exit 1
fi
if [[ "${FAIL_RESTORE:-0}" == "1" && "$1" == *".kontext-backup."* && "$2" == *"/dist/Kontext.app" ]]; then
  exit 1
fi
exec /bin/mv "$@"
''',
        )
        failed = self.run_script("package-app.sh", env=env_with_path(swap_bin, fake_bin))
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("restored previous bundle", failed.stderr)
        self.assertTrue(app_path.is_symlink())
        self.assertEqual(os.readlink(app_path), str(dangling_target))
        self.assertEqual([entry.name for entry in dist_dir.iterdir()], ["Kontext.app"])

        unrestored = self.run_script(
            "package-app.sh",
            env=env_with_path(swap_bin, fake_bin, FAIL_RESTORE="1"),
        )
        self.assertNotEqual(unrestored.returncode, 0)
        self.assertIn("could not restore previous bundle", unrestored.stderr)
        self.assertFalse(app_path.is_symlink())
        self.assertFalse(app_path.exists())
        backups = list(dist_dir.glob(".kontext-backup.*"))
        self.assertEqual(len(backups), 1)
        backup_app = backups[0] / "Kontext.app"
        self.assertTrue(backup_app.is_symlink())
        self.assertEqual(os.readlink(backup_app), str(dangling_target))
        self.assertEqual(list(dist_dir.glob(".kontext-package.*")), [])

        shutil.rmtree(backups[0])
        app_path.symlink_to(dangling_target)
        succeeded = self.run_script("package-app.sh", env=env_with_path(fake_bin))
        self.assertEqual(succeeded.returncode, 0, succeeded.stdout + succeeded.stderr)
        self.assertFalse(app_path.is_symlink())
        self.assertTrue(app_path.is_dir())
        self.assertFalse(dangling_target.exists())
        self.assertEqual([entry.name for entry in dist_dir.iterdir()], ["Kontext.app"])

    def test_build_release_artifacts_atomic_staging_preserves_previous_on_every_failure(self):
        self.git("init", "-q")
        self.install_dist_app()
        fake_bin = self.prepare_staged_build_stubs()
        base_env = env_with_path(fake_bin)

        artifacts, before = self.make_previous_release_set()
        sign_update_backup = (self.tools / "sign_update").read_text()
        (self.tools / "sign_update").unlink()
        result = self.run_script("build-release-artifacts.sh", env=base_env)
        write_executable(self.tools / "sign_update", sign_update_backup)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("sign_update", result.stderr)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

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

        artifacts, before = self.make_previous_release_set()
        hdiutil_backup = (fake_bin / "hdiutil").read_text()
        write_executable(fake_bin / "hdiutil", "#!/bin/sh\nexit 1\n")
        result = self.run_script("build-release-artifacts.sh", env=base_env)
        write_executable(fake_bin / "hdiutil", hdiutil_backup)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

        artifacts, before = self.make_previous_release_set()
        appcast_backup = (self.tools / "generate_appcast").read_text()
        write_executable(self.tools / "generate_appcast", "#!/bin/sh\nexit 0\n")
        result = self.run_script("build-release-artifacts.sh", env=base_env)
        write_executable(self.tools / "generate_appcast", appcast_backup)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("appcast.xml", result.stderr)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

        artifacts, before = self.make_previous_release_set()
        original_plist = self.info_plist.read_bytes()
        update_plist(self.info_plist, SUPublicEDKey=TEST_WRONG_PUBLIC_KEY)
        self.update_info(self.root / "dist/Kontext.app", SUPublicEDKey=TEST_WRONG_PUBLIC_KEY)
        result = self.run_script("build-release-artifacts.sh", env=base_env)
        self.info_plist.write_bytes(original_plist)
        self.install_dist_app()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SUPublicEDKey", result.stderr)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

        artifacts, before = self.make_previous_release_set()
        swap_bin = self.root / "swap-fail-bin"
        swap_bin.mkdir()
        write_executable(
            swap_bin / "mv",
            '''#!/bin/zsh
if [[ "$1" == *".release-staging."* && "$2" == *"/dist/release" ]]; then
  exit 1
fi
exec /bin/mv "$@"
''',
        )
        swap_env = env_with_path(swap_bin, fake_bin)
        result = self.run_script("build-release-artifacts.sh", env=swap_env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("restored previous artifacts", result.stderr)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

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

    def test_build_release_artifacts_replaces_broken_symlink_and_restores_on_failure(self):
        self.git("init", "-q")
        self.install_dist_app()
        fake_bin = self.prepare_staged_build_stubs()
        base_env = env_with_path(fake_bin)
        release_dir = self.root / "dist/release"
        dangling_target = self.root / "missing-release-target"
        release_dir.symlink_to(dangling_target)

        swap_bin = self.root / "release-symlink-swap-fail-bin"
        swap_bin.mkdir()
        write_executable(
            swap_bin / "mv",
            '''#!/bin/zsh
if [[ "$1" == *".release-staging."* && "$2" == *"/dist/release" ]]; then
  exit 1
fi
if [[ "${FAIL_RESTORE:-0}" == "1" && "$1" == *".release-backup."* && "$2" == *"/dist/release" ]]; then
  exit 1
fi
exec /bin/mv "$@"
''',
        )
        failed = self.run_script(
            "build-release-artifacts.sh",
            env=env_with_path(swap_bin, fake_bin),
        )
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("restored previous artifacts", failed.stderr)
        self.assertTrue(release_dir.is_symlink())
        self.assertEqual(os.readlink(release_dir), str(dangling_target))
        self.assert_no_staging_leftovers()

        unrestored = self.run_script(
            "build-release-artifacts.sh",
            env=env_with_path(swap_bin, fake_bin, FAIL_RESTORE="1"),
        )
        self.assertNotEqual(unrestored.returncode, 0)
        self.assertIn("could not restore previous artifacts", unrestored.stderr)
        self.assertFalse(release_dir.is_symlink())
        self.assertFalse(release_dir.exists())
        backups = list((self.root / "dist").glob(".release-backup.*"))
        self.assertEqual(len(backups), 1)
        backup_dir = backups[0] / "release"
        self.assertTrue(backup_dir.is_symlink())
        self.assertEqual(os.readlink(backup_dir), str(dangling_target))
        self.assertEqual(list((self.root / "dist").glob(".release-staging.*")), [])

        shutil.rmtree(backups[0])
        release_dir.symlink_to(dangling_target)
        succeeded = self.run_script("build-release-artifacts.sh", env=base_env)
        self.assertEqual(succeeded.returncode, 0, succeeded.stdout + succeeded.stderr)
        self.assertFalse(release_dir.is_symlink())
        self.assertTrue(release_dir.is_dir())
        self.assertFalse(dangling_target.exists())
        self.assertEqual(
            sorted(path.name for path in release_dir.iterdir()),
            sorted([self.dmg_name, "appcast.xml", "SHA256SUMS", "RELEASE_NOTES.md"]),
        )
        self.assert_no_staging_leftovers()

    def test_build_release_artifacts_trailing_slash_symlink_is_not_dereferenced(self):
        self.git("init", "-q")
        self.install_dist_app()
        fake_bin = self.prepare_staged_build_stubs()
        expected_artifacts = sorted(
            [self.dmg_name, "appcast.xml", "SHA256SUMS", "RELEASE_NOTES.md"]
        )
        release_dir = self.root / "dist/release"
        release_dir.parent.mkdir(parents=True, exist_ok=True)

        dangling_target = self.root / "missing-trailing-slash-target"
        release_dir.symlink_to(dangling_target)
        broken_result = self.run_script(
            "build-release-artifacts.sh",
            env=env_with_path(fake_bin, KONTEXT_RELEASE_DIR=f"{release_dir}/"),
        )
        self.assertEqual(broken_result.returncode, 0, broken_result.stdout + broken_result.stderr)
        self.assertFalse(release_dir.is_symlink())
        self.assertTrue(release_dir.is_dir())
        self.assertFalse(dangling_target.exists())
        self.assertEqual(sorted(path.name for path in release_dir.iterdir()), expected_artifacts)
        self.assert_no_staging_leftovers()

        shutil.rmtree(release_dir)
        external_dir = self.root / "external-release-target"
        external_dir.mkdir()
        (external_dir / "keep.txt").write_text("external-sentinel\n")
        external_before = self.snapshot_directory_hashes(external_dir)
        release_dir.symlink_to(external_dir)
        valid_result = self.run_script(
            "build-release-artifacts.sh",
            env=env_with_path(fake_bin, KONTEXT_RELEASE_DIR=f"{release_dir}///"),
        )
        self.assertEqual(valid_result.returncode, 0, valid_result.stdout + valid_result.stderr)
        self.assertFalse(release_dir.is_symlink())
        self.assertTrue(release_dir.is_dir())
        self.assertTrue(external_dir.is_dir())
        self.assertEqual(self.snapshot_directory_hashes(external_dir), external_before)
        self.assertEqual(sorted(path.name for path in release_dir.iterdir()), expected_artifacts)
        self.assert_no_staging_leftovers()

    def test_verify_release_artifacts_require_notes_flag_preserves_downloaded_mode(self):
        env = self.stub_signature_verifier()
        staged = self.root / "staged release"
        self.make_artifacts(staged)

        result = self.run_script("verify-release-artifacts.sh", staged, env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

        result = self.run_script(
            "verify-release-artifacts.sh", "--require-release-notes", staged, env=env
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Release notes are missing", result.stderr)

        (staged / "RELEASE_NOTES.md").write_text("")
        result = self.run_script(
            "verify-release-artifacts.sh", "--require-release-notes", staged, env=env
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Release notes are empty", result.stderr)

        (staged / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        result = self.run_script(
            "verify-release-artifacts.sh", "--require-release-notes", staged, env=env
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_next_version_continues_todays_sequence(self):
        shutil.copy2(REPOSITORY / "scripts/next-version.sh", self.scripts)
        self.git("init", "-q")
        self.git("commit", "-q", "--allow-empty", "-m", "t")
        fake_bin = self.root / "bin"
        fake_bin.mkdir()
        write_executable(
            fake_bin / "date", '#!/bin/sh\n[ "$TZ" = UTC ] && echo 26.11.2\n')
        env = env_with_path(fake_bin)

        def next_version():
            result = self.run_script("next-version.sh", env=env)
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout.strip()

        self.assertEqual(next_version(), "26.11.2.1")
        for tag in ("v1.5.0", "release-99", "v99.2.30.1", "99.12.31.1", "v26.11.1.4"):
            self.git("tag", tag)
        self.assertEqual(next_version(), "26.11.2.1")
        self.git("tag", "v26.11.2.9")
        self.assertEqual(next_version(), "26.11.2.10")
        self.git("tag", "v26.11.2.10")
        self.assertEqual(next_version(), "26.11.2.11")
        self.git("tag", "v26.11.22.7")
        rejected = self.run_script("next-version.sh", env=env)
        self.assertNotEqual(rejected.returncode, 0)
        self.assertEqual(rejected.stdout.strip(), "")
        self.assertIn("v26.11.22.7", rejected.stderr)

    def test_release_version_must_strictly_increase_against_git_tags(self):
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n',
            write_changelog=False,
        )
        self.git("commit", "-q", "--allow-empty", "-m", "t")
        env = env_with_path(fake_bin, BUILD_MARKER=build_marker)

        def set_version(version, date):
            for plist_path in (self.info_plist, self.extension_info_plist):
                update_plist(
                    plist_path, CFBundleShortVersionString=version, CFBundleVersion=version
                )
            (self.root / "CHANGELOG.md").write_text(
                f"## {version} — {date}\n\nFixture notes.\n"
            )

        set_version("26.12.18.9", "2026-12-18")
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        for tag in ("v1.5.0", "release-99", "v99.2.30.1", "v99.13.1.1", "99.12.31.1", "v26.12.18.8"):
            self.git("tag", tag)
        build_marker.unlink()
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        self.git("tag", "v26.12.18.9")
        build_marker.unlink()
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("v26.12.18.9", result.stderr)
        self.assertIn("already exists", result.stderr)
        self.assertFalse(build_marker.exists())

        set_version("26.12.18.10", "2026-12-18")
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        self.git("tag", "-d", "v26.12.18.9")
        self.git("tag", "v26.12.18.10")
        set_version("26.12.18.9", "2026-12-18")
        build_marker.unlink()
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("v26.12.18.10", result.stderr)
        self.assertIn("strictly greater", result.stderr)
        self.assertFalse(build_marker.exists())

        self.git("tag", "v27.1.1.1")
        set_version("26.12.18.11", "2026-12-18")
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("v27.1.1.1", result.stderr)
        self.assertIn("strictly greater", result.stderr)
        self.assertFalse(build_marker.exists())

    def test_build_release_artifacts_blocks_non_increasing_version_before_touching_artifacts(self):
        self.git("init", "-q")
        self.git("commit", "-q", "--allow-empty", "-m", "t")
        write_executable(
            self.tools / "generate_appcast", "#!/bin/sh\necho unexpected >&2\nexit 99\n"
        )
        write_executable(
            self.scripts / "make-dmg.sh", "#!/bin/sh\necho unexpected >&2\nexit 99\n"
        )
        write_executable(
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
                self.git("tag", tag)
                result = self.run_script("build-release-artifacts.sh")
                self.git("tag", "-d", tag)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(expected_message, result.stderr)
                self.assertEqual(sentinel.read_text(), "keep me\n")
                self.assertEqual(
                    sorted(path.name for path in artifacts.iterdir()), ["sentinel.txt"]
                )

    def test_already_tagged_release_still_allows_artifact_and_metadata_verification(self):
        self.git("init", "-q")
        self.git("commit", "-q", "--allow-empty", "-m", "t")
        self.git("tag", f"v{HOST_VERSION}")
        (self.root / "CHANGELOG.md").write_text(
            f"## {HOST_VERSION} — 2026-11-22\n\nFixture notes.\n"
        )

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

        env = self.stub_signature_verifier()
        for mode, _, arguments in self.artifact_modes():
            with self.subTest(mode=mode):
                result = self.run_script("verify-release-artifacts.sh", *arguments, env=env)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_missing_signature_tool_blocks_verification(self):
        artifacts = self.root / "dist/release"
        self.make_artifacts(artifacts)
        (artifacts / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        (self.tools / "sign_update").unlink()
        result = self.run_script("verify-release-artifacts.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("sign_update", result.stderr)

    def test_signature_is_verified_against_the_trusted_public_key(self):
        downloaded = self.root / "downloaded"
        self.make_artifacts(downloaded)
        result = self.run_script("verify-release-artifacts.sh", downloaded)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

        update_plist(self.info_plist, SUPublicEDKey=TEST_WRONG_PUBLIC_KEY)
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

    def test_secret_scan_rejects_private_keys_and_token_patterns_without_disclosing_them(self):
        env = self.stub_signature_verifier()
        raw32 = base64.b64encode(bytes(range(32))).decode()
        raw96 = base64.b64encode(bytes(range(96))).decode()
        candidates = (
            ("32-byte", raw32),
            ("96-byte", raw96),
            ("assigned-32-byte", "KEY=" + raw32),
            ("assigned-96-byte", "KEY=" + raw96),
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
        local = self.root / "dist/release"
        downloaded = self.root / "downloaded release"

        def check_rejected(directory, location, secret, arguments, label, mode):
            with self.subTest(label=label, mode=mode, location=location):
                self.make_artifacts(directory)
                notes = directory / "RELEASE_NOTES.md"
                if location == "appcast":
                    appcast = directory / "appcast.xml"
                    appcast.write_text(appcast.read_text().replace(
                        "</item>", f"      <description>{secret}</description>\n    </item>", 1
                    ))
                    self.write_checksums(directory)
                    notes.write_text("Fixture notes\n")
                    artifact_name = "appcast.xml"
                else:
                    notes.write_text(f"Fixture notes\n{secret}\n")
                    artifact_name = "RELEASE_NOTES.md"
                result = self.run_script("verify-release-artifacts.sh", *arguments, env=env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(artifact_name, result.stderr)
                self.assertNotIn(secret.removeprefix("KEY="), result.stdout + result.stderr)

        for index, (label, secret) in enumerate(candidates):
            location = "appcast" if index % 2 == 0 else "release-notes"
            check_rejected(local, location, secret, (), label, "local")
        for label, secret, location in (
            ("32-byte", candidates[0][1], "appcast"),
            ("assigned-96-byte", candidates[3][1], "release-notes"),
            ("pem-rsa", candidates[4][1], "appcast"),
            ("sk-proj", candidates[10][1], "release-notes"),
        ):
            check_rejected(downloaded, location, secret, (downloaded,), label, "downloaded")

        for mode, directory, arguments in self.artifact_modes():
            with self.subTest(case="public-key", mode=mode):
                (directory / "RELEASE_NOTES.md").write_text(f"Fixture notes\nSUPublicEDKey: {TEST_PUBLIC_KEY}\n")
                result = self.run_script("verify-release-artifacts.sh", *arguments, env=env)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_default_verification_still_requires_local_notes(self):
        env = self.stub_signature_verifier()
        artifacts = self.root / "dist/release"
        self.make_artifacts(artifacts)
        notes = artifacts / "RELEASE_NOTES.md"
        notes.write_text("Fixture notes\n")
        result = self.run_script("verify-release-artifacts.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        notes.unlink()
        result = self.run_script("verify-release-artifacts.sh", env=env)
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
            ("extension-missing", f"{EXTENSION}/Contents/Resources/en.lproj",
             None, "FinderSync Contents/Resources"),
            ("extension-extra", None,
             f"{EXTENSION}/Contents/Resources/Extra.txt",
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
                self.resign(app, remove or add)
                self.assert_static_smoke_fails(app, message)

    def test_bundle_rejects_empty_localization_files(self):
        app = self.new_bundle("empty-localization")
        for relative, original in (
            ("Contents/Resources/ru.lproj/Localizable.strings", LOCALIZATION_TABLES[("host", "ru")]),
            (
                f"{EXTENSION}/Contents/Resources/en.lproj/Localizable.strings",
                LOCALIZATION_TABLES[("extension", "en")],
            ),
        ):
            with self.subTest(path=relative):
                path = app / relative
                path.write_text("")
                self.resign(app, relative)
                self.assert_static_smoke_fails(app, "Localizable.strings")
                path.write_text(original)
                self.resign(app, relative)

    def test_package_app_copies_only_localizable_strings_from_lproj(self):
        (self.root / "Sources/Kontext/Resources/ru.lproj/.DS_Store").write_bytes(b"stray")
        (self.root / "Sources/Kontext/Resources/en.lproj/Localizable.strings~").write_text("backup\n")
        (self.root / "Sources/KontextFinderSync/Resources/ru.lproj/notes.txt").write_text("stray\n")
        nested = self.root / "Sources/KontextFinderSync/Resources/en.lproj/extra"
        nested.mkdir()
        (nested / "stray.txt").write_text("stray\n")

        _, fake_bin = self.prepare_package_fixture()
        env = env_with_path(fake_bin)
        result = self.run_script("package-app.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

        packaged_app = self.root / "dist/Kontext.app"
        for lproj, expected in (
            (packaged_app / "Contents/Resources/ru.lproj", LOCALIZATION_TABLES[("host", "ru")]),
            (packaged_app / "Contents/Resources/en.lproj", LOCALIZATION_TABLES[("host", "en")]),
            (
                packaged_app / f"{EXTENSION}/Contents/Resources/ru.lproj",
                LOCALIZATION_TABLES[("extension", "ru")],
            ),
            (
                packaged_app / f"{EXTENSION}/Contents/Resources/en.lproj",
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
                f"{EXTENSION}/Contents/Resources/ru.lproj/notes.txt",
                False,
                "FinderSync ru.lproj",
            ),
            (
                "extension-extra-dir",
                f"{EXTENSION}/Contents/Resources/en.lproj/subdir",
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
                self.resign(app, relative)
                self.assert_static_smoke_fails(
                    app, label, "must contain exactly [Localizable.strings]"
                )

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
                f"{EXTENSION}/Contents/Resources/ru.lproj/Localizable.strings",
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
                self.resign(app, relative)
                self.assert_static_smoke_fails(app, message)

    def test_bundle_rejects_syntax_broken_localization_files(self):
        cases = (
            ("host-ru", "Contents/Resources/ru.lproj/Localizable.strings", "Host ru.lproj"),
            (
                "extension-en",
                f"{EXTENSION}/Contents/Resources/en.lproj/Localizable.strings",
                "FinderSync en.lproj",
            ),
        )
        for name, relative, label in cases:
            with self.subTest(case=name):
                app = self.new_bundle(f"lproj-syntax-{name}")
                (app / relative).write_text('"broken" = "unterminated\n')
                self.resign(app, relative)
                self.assert_static_smoke_fails(app, label, "failed syntax check")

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
                f"{EXTENSION}/Contents/Resources/en.lproj/Localizable.strings",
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
                f"{EXTENSION}/Contents/Resources/ru.lproj/Localizable.strings",
                LOCALIZATION_TABLES[("host", "ru")],
                "FinderSync ru.lproj",
            ),
        )
        for name, relative, content, label in cases:
            with self.subTest(case=name):
                app = self.new_bundle(f"lproj-swapped-{name}")
                (app / relative).write_text(content)
                self.resign(app, relative)
                self.assert_static_smoke_fails(app, label, "does not match source table")

    def test_bundle_rejects_private_files_and_sparkle_headers(self):
        versions = f"{SPARKLE_FRAMEWORK}/Versions/B"
        cases = (
            ("claude", f"{versions}/Resources/.claude/skills/release/SKILL.md",
             ("private file", ".claude")),
            ("agents", f"{versions}/Resources/.agents/skills/release/SKILL.md",
             ("private file", ".agents")),
            ("header", f"{versions}/Headers/Sparkle.h", ("Sparkle header", "Headers")),
            ("modulemap", f"{versions}/Modules/module.modulemap", ("Sparkle header",)),
            ("swiftpm-bundle", f"{versions}/Resources/Kontext_Kontext.bundle/Info.plist",
             ("SwiftPM resource bundle", "Kontext_Kontext.bundle")),
        )
        for name, relative, messages in cases:
            with self.subTest(case=name):
                app = self.new_bundle(f"injected-{name}")
                injected = app / relative
                injected.parent.mkdir(parents=True)
                injected.write_text("fixture\n")
                self.resign(app, relative)
                self.assert_static_smoke_fails(app, *messages)

    def test_bundle_rejects_non_arm64_binaries(self):
        for name, relative in (
            ("main", "Contents/MacOS/Kontext"),
            ("nested", f"{SPARKLE_FRAMEWORK}/Versions/B/Sparkle"),
            ("appex", EXTENSION_EXECUTABLE),
        ):
            with self.subTest(binary=name):
                app = self.new_bundle(f"architecture-{name}")
                binary = app / relative
                copy_executable(self.stub_binaries["x86_64"], binary)
                self.resign(app, relative)
                self.assert_static_smoke_fails(app, "arm64", "x86_64")

    def test_bundle_rejects_nested_lipo_failures_and_non_exact_arm64(self):
        app = self.new_bundle("nested-lipo")
        fake_bin = self.root / "fake-lipo-bin"
        fake_bin.mkdir()
        write_executable(fake_bin / "lipo", FAKE_LIPO_SCRIPT)
        base_env = env_with_path(fake_bin)
        for mode, expected in (
            ("empty", "empty architecture list"),
            ("error", "Could not inspect Mach-O architectures"),
            ("arm64e", "arm64e"),
            ("x86_64", "x86_64"),
            ("arm64 x86_64", "arm64 x86_64"),
        ):
            with self.subTest(mode=mode):
                self.assert_static_smoke_fails(
                    app, expected, env=dict(base_env, FAKE_LIPO_MODE=mode)
                )

        with self.subTest(mode="arm64"):
            result = self.run_static_smoke(app, env=dict(base_env, FAKE_LIPO_MODE="arm64"))
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("Static checks passed", result.stdout)

    def test_bundle_rejects_special_files_and_unreadable_entries(self):
        with self.subTest(case="fifo"):
            app = self.new_bundle("fifo-bundle")
            fifo_path = app / SPARKLE_FRAMEWORK / "Versions/B/Resources/pipe.fifo"
            os.mkfifo(fifo_path)
            started = time.monotonic()
            result = self.run_static_smoke(app)
            elapsed = time.monotonic() - started
            self.assertNotEqual(result.returncode, 0)
            self.assertLess(elapsed, 10.0)
            self.assertIn("special file", result.stderr)

        with self.subTest(case="unreadable-file"):
            app = self.new_bundle("unreadable-file")
            secret_file = app / SPARKLE_FRAMEWORK / "Versions/B/Resources/locked.dat"
            secret_file.write_bytes(b"data")
            secret_file.chmod(0o000)
            self.addCleanup(secret_file.chmod, 0o644)
            self.assert_static_smoke_fails(app, "Could not read bundle file header")

        with self.subTest(case="unreadable-dir"):
            app = self.new_bundle("unreadable-dir")
            locked_dir = app / SPARKLE_FRAMEWORK / "Versions/B/Resources/locked"
            locked_dir.mkdir()
            (locked_dir / "hidden.bin").write_bytes(b"data")
            locked_dir.chmod(0o000)
            self.addCleanup(locked_dir.chmod, 0o755)
            self.assert_static_smoke_fails(app, "Could not traverse bundle directory")

    def prepare_package_fixture(self, universal_sparkle=False):
        (self.root / "Sources/Kontext/Resources/Kontext.icns").write_bytes(b"fixture icon\n")
        bin_dir = self.root / "fake-release-bin"
        copy_executable(self.stub_binaries["host"], bin_dir / "Kontext")
        copy_executable(self.stub_binaries["appex"], bin_dir / "KontextFinderSync")
        framework = bin_dir / "Sparkle.framework"
        self.make_sparkle_framework(framework, universal=universal_sparkle)
        codesign(
            framework / "Versions/B/Autoupdate", "--options", "runtime",
            "--entitlements", self.autoupdate_entitlements_path,
        )

        fake_bin = self.root / "fake-package-bin"
        fake_bin.mkdir()
        write_executable(fake_bin / "swift", f'''#!/bin/sh
for arg in "$@"; do
  if [ "$arg" = "--show-bin-path" ]; then
    printf '%s\\n' '{bin_dir}'
    exit 0
  fi
done
exit 0
''')
        return framework, fake_bin

    def test_package_app_fails_closed_on_sparkle_macho_and_special_files(self):
        framework, fake_bin = self.prepare_package_fixture(universal_sparkle=True)
        env = env_with_path(fake_bin)

        with self.subTest(case="universal-sparkle-thinned-cleanly"):
            result = self.run_script("package-app.sh", env=env)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("Packaged ", result.stdout)
            packaged_sparkle = self.root / "dist/Kontext.app" / SPARKLE_FRAMEWORK / "Versions/B"
            for helper in ("Autoupdate", "Updater.app"):
                with self.subTest(hardened_runtime=helper):
                    details = subprocess.run(
                        ["codesign", "-dv", str(packaged_sparkle / helper)],
                        text=True, capture_output=True, timeout=30,
                    )
                    self.assertEqual(details.returncode, 0, details.stderr)
                    self.assertRegex(details.stderr, r"flags=0x[0-9a-f]+\([^)]*\bruntime\b")
            autoupdate_entitlements = subprocess.run(
                [
                    "codesign", "-d", "--entitlements", ":-",
                    str(packaged_sparkle / "Autoupdate"),
                ],
                text=True, capture_output=True, timeout=30,
            )
            self.assertEqual(
                autoupdate_entitlements.returncode, 0, autoupdate_entitlements.stderr
            )
            self.assertIn(
                "org.sparkle-project.Sparkle.Autoupdate",
                autoupdate_entitlements.stdout,
            )

        with self.subTest(case="fifo-in-sparkle"):
            fifo_path = framework / "Versions/B/Resources/pipe.fifo"
            os.mkfifo(fifo_path)
            try:
                started = time.monotonic()
                result = self.run_script("package-app.sh", env=env)
                elapsed = time.monotonic() - started
                self.assertNotEqual(result.returncode, 0)
                self.assertLess(elapsed, 10.0)
                self.assertIn("special file", result.stderr)
            finally:
                fifo_path.unlink(missing_ok=True)

        write_executable(fake_bin / "lipo", FAKE_LIPO_SCRIPT)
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
                link = app / SPARKLE_FRAMEWORK / "Resources"
                link.unlink()
                link.symlink_to(target)
                self.assert_static_smoke_fails(app, "symlink", message)

    def test_bundle_rejects_invalid_signature(self):
        app = self.new_bundle("bad-signature")
        icon = app / "Contents/Resources/Kontext.icns"
        icon.write_bytes(icon.read_bytes() + b"tampered")
        self.assert_static_smoke_fails(app)

    def test_bundle_rejects_mutated_sparkle_fields(self):
        cases = (
            ("feed-insecure", {"SUFeedURL": "http://insecure.invalid/appcast.xml"},
             ("SUFeedURL", "HTTPS")),
            ("feed-mismatch", {"SUFeedURL": "https://other.invalid/appcast.xml"},
             ("SUFeedURL", "does not match")),
            ("key-short", {"SUPublicEDKey": "fixture-public-key"},
             ("SUPublicEDKey", "32-byte", "base64")),
            ("key-mismatch", {"SUPublicEDKey": base64.b64encode(b"\x01" * 32).decode()},
             ("SUPublicEDKey", "does not match")),
            ("automatic-checks", {"SUEnableAutomaticChecks": False},
             ("SUEnableAutomaticChecks", "true")),
            ("automatic-update", {"SUAutomaticallyUpdate": True},
             ("SUAutomaticallyUpdate", "false")),
            ("verify-before-extraction", {"SUVerifyUpdateBeforeExtraction": False},
             ("SUVerifyUpdateBeforeExtraction", "true")),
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
            ("verify-before-extraction-string", {"SUVerifyUpdateBeforeExtraction": "true"},
             ("SUVerifyUpdateBeforeExtraction", "boolean", "str")),
        )
        for name, changes, messages in cases:
            with self.subTest(field=name):
                app = self.new_bundle(f"sparkle-{name}")
                self.update_info(app, **changes)
                self.assert_static_smoke_fails(app, *messages)

    def test_bundle_rejects_simultaneous_source_and_packaged_update_contract_drift(self):
        cases = (
            ("foreign-feed", {"SUFeedURL": "https://other.invalid/appcast.xml"},
             ("SUFeedURL", "canonical feed URL")),
            ("verify-before-extraction-disabled",
             {"SUVerifyUpdateBeforeExtraction": False},
             ("SUVerifyUpdateBeforeExtraction",)),
        )
        original_source = self.info_plist.read_bytes()
        for name, changes, messages in cases:
            with self.subTest(case=name):
                self.info_plist.write_bytes(original_source)
                update_plist(self.info_plist, **changes)
                app = self.new_bundle(f"simultaneous-{name}")
                self.assert_static_smoke_fails(app, *messages)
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
                self.assert_static_smoke_fails(app, *messages)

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
                self.assert_static_smoke_fails(app, *messages)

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
                self.assert_static_smoke_fails(app, *messages)

    def test_bundle_rejects_missing_extension_main_symbol(self):
        app = self.new_bundle("missing-extension-main")
        executable = app / EXTENSION_EXECUTABLE
        copy_executable(self.stub_binaries["arm64"], executable)
        self.resign(app, EXTENSION_EXECUTABLE)
        self.assert_static_smoke_fails(app, "_NSExtensionMain")

    def test_bundle_rejects_host_missing_rpath_or_sparkle_linkage(self):
        cases = (
            ("missing-rpath", "host-no-rpath", ("LC_RPATH", "@executable_path/../Frameworks")),
            ("missing-sparkle", "host-no-sparkle", ("Sparkle.framework",)),
        )
        for name, binary_key, messages in cases:
            with self.subTest(case=name):
                app = self.new_bundle(f"host-linkage-{name}")
                host_exec = app / "Contents/MacOS/Kontext"
                copy_executable(self.stub_binaries[binary_key], host_exec)
                self.resign(app, "Contents/MacOS/Kontext")
                self.assert_static_smoke_fails(app, *messages)

    def test_bundle_enforces_extension_linkage_rpath_and_symbol_isolation(self):
        with self.subTest(case="system-rpath-allowed"):
            app = self.new_bundle("appex-system-rpath")
            executable = app / EXTENSION_EXECUTABLE
            copy_executable(self.stub_binaries["appex-with-system-rpath"], executable)
            self.resign(app, EXTENSION_EXECUTABLE)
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
                executable = app / EXTENSION_EXECUTABLE
                copy_executable(self.stub_binaries[binary_key], executable)
                self.resign(app, EXTENSION_EXECUTABLE)
                self.assert_static_smoke_fails(app, *messages)

    def test_bundle_fails_closed_when_otool_or_nm_fails(self):
        app = self.new_bundle("tool-failure")
        for tool in ("otool", "nm"):
            with self.subTest(tool=tool):
                fake_bin = self.root / f"failing-{tool}-bin"
                fake_bin.mkdir()
                write_executable(
                    fake_bin / tool,
                    f"#!/bin/sh\necho 'simulated {tool} error' >&2\nexit 1\n",
                )
                env = env_with_path(fake_bin)
                self.assert_static_smoke_fails(app, "Could not inspect", env=env)

    def test_bundle_rejects_sparkle_helper_without_runtime_flag(self):
        for helper in (
            "XPCServices/Downloader.xpc", "XPCServices/Installer.xpc",
            "Updater.app", "Autoupdate",
        ):
            with self.subTest(helper=helper):
                app = self.new_bundle(f"helper-no-runtime-{helper.replace('/', '-')}")
                framework = app / SPARKLE_FRAMEWORK
                codesign(framework / "Versions/B" / helper)
                codesign(framework)
                codesign(app)
                self.assert_static_smoke_fails(app, "hardened runtime", helper)

        with self.subTest(case="missing-xpc-helper"):
            app = self.new_bundle("xpc-missing")
            framework = app / SPARKLE_FRAMEWORK
            shutil.rmtree(framework / "Versions/B/XPCServices/Downloader.xpc")
            codesign(framework)
            codesign(app)
            self.assert_static_smoke_fails(
                app, "Sparkle helper bundle is missing or not a directory", "Downloader.xpc"
            )

    def test_bundle_rejects_missing_or_wrong_sparkle_autoupdate_entitlement(self):
        with self.subTest(case="missing"):
            app = self.new_bundle("autoupdate-no-entitlements")
            framework = app / SPARKLE_FRAMEWORK
            codesign(framework / "Versions/B/Autoupdate", "--options", "runtime")
            codesign(framework)
            codesign(app)
            self.assert_static_smoke_fails(app, "Autoupdate", "entitlements")

        with self.subTest(case="wrong-value"):
            app = self.new_bundle("autoupdate-wrong-entitlements")
            framework = app / SPARKLE_FRAMEWORK
            wrong_entitlements = self.root / "wrong-autoupdate.entitlements"
            write_plist(
                wrong_entitlements,
                {"com.apple.application-identifier": "org.example.Wrong"},
            )
            codesign(
                framework / "Versions/B/Autoupdate", "--options", "runtime",
                "--entitlements", wrong_entitlements,
            )
            codesign(framework)
            codesign(app)
            self.assert_static_smoke_fails(
                app, "Autoupdate", "com.apple.application-identifier"
            )

    def test_bundle_rejects_missing_or_incomplete_entitlements(self):
        with self.subTest(case="missing-entitlements"):
            app = self.new_bundle("entitlements-missing")
            appex = app / EXTENSION
            codesign(appex)
            codesign(app)
            self.assert_static_smoke_fails(app, "entitlements")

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
                write_plist(path, entitlements)
                self.sign_extension(app, entitlements_path=path)
                codesign(app)
                self.assert_static_smoke_fails(app, *messages)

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
                write_plist(path, entitlements)
                self.sign_extension(app, entitlements_path=path)
                codesign(app)
                self.assert_static_smoke_fails(app, *messages)

    def test_varied_xml_formatting_and_checksum_order_pass_in_both_modes(self):
        env = self.stub_signature_verifier()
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
                    result = self.run_script("verify-release-artifacts.sh", *arguments, env=env)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_fields_split_across_two_items_are_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace(
                "<enclosure ",
                "</item>\n    <item>\n      <enclosure ",
                1,
            )
            self.write_appcast(directory, xml)

        self.assert_verification_fails_in_modes(mutate, "exactly one update <item>")

    def test_false_match_inside_xml_comment_is_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace(
                "<sparkle:version>26.11.22.1</sparkle:version>",
                "<!-- <sparkle:version>26.11.22.1</sparkle:version> -->\n"
                "      <sparkle:version>26.11.1.1</sparkle:version>",
                1,
            )
            self.write_appcast(directory, xml)

        self.assert_verification_fails_in_modes(
            mutate, "does not describe version 26.11.22.1"
        )

    def test_malformed_appcast_xml_is_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace("</channel>", "", 1)
            self.write_appcast(directory, xml)

        self.assert_verification_fails_in_modes(mutate, "not valid XML")

    def test_plain_http_release_notes_link_is_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace(
                "<sparkle:releaseNotesLink>https://",
                "<sparkle:releaseNotesLink>http://",
                1,
            )
            self.write_appcast(directory, xml)

        self.assert_verification_fails_in_modes(mutate, "plain HTTP address")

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
                self.assert_verification_fails_in_modes(mutate, reason)

    def test_two_matching_enclosures_are_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory)
            start = xml.index("<enclosure ")
            end = xml.index("/>", start) + 2
            enclosure = xml[start:end]
            self.write_appcast(directory, xml.replace(enclosure, enclosure + "\n      " + enclosure, 1))

        self.assert_verification_fails_in_modes(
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

        def duplicate(directory):
            checksums = directory / "SHA256SUMS"
            lines = checksums.read_text().splitlines()
            checksums.write_text("\n".join(lines + [lines[0]]) + "\n")

        def wrong_digest(directory):
            checksums = directory / "SHA256SUMS"
            lines = checksums.read_text().splitlines()
            _, name = lines[0].split("  ", 1)
            lines[0] = "0" * 64 + "  " + name
            checksums.write_text("\n".join(lines) + "\n")

        env = self.stub_signature_verifier()
        for label, mutate, reason in (
            ("missing appcast", without("appcast.xml"), "missing an entry for: appcast.xml"),
            ("missing dmg", without(self.dmg_name), "missing an entry for: " + self.dmg_name),
            ("duplicate", duplicate, "duplicate entry for: " + self.dmg_name),
            ("wrong digest", wrong_digest, "Checksums do not match the artifacts"),
        ):
            with self.subTest(case=label):
                self.assert_verification_fails_in_modes(mutate, reason, ("local",), env=env)
        with self.subTest(case="missing appcast"):
            self.assert_verification_fails_in_modes(
                without("appcast.xml"), "missing an entry for: appcast.xml", ("downloaded",), env=env
            )

    def test_checksum_entries_are_validated_before_shasum_runs(self):
        fake_bin = self.root / "fake-bin"
        fake_bin.mkdir()
        marker = self.root / "shasum-ran"
        write_executable(
            fake_bin / "shasum", f"#!/bin/sh\ntouch '{marker}'\nexit 0\n"
        )
        env = env_with_path(fake_bin)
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
            with self.subTest(case=label):
                self.assert_verification_fails_in_modes(
                    mutate, reason, ("local",), hidden=marker
                )
        with self.subTest(case="http-url"):
            self.assert_verification_fails_in_modes(
                mutate_http_url, "plain HTTP address", ("downloaded",), hidden=marker
            )

        original_sign_update = (self.tools / "sign_update").read_text()
        try:
            write_executable(
                self.tools / "sign_update",
                f"#!/bin/zsh\nprint -r -- 'STDOUT-{marker}'\nprint -u2 -r -- 'STDERR-{marker}'\nexit 1\n",
            )
            self.assert_verification_fails_in_modes(
                None, "published signature", ("local",), hidden=marker
            )
        finally:
            write_executable(self.tools / "sign_update", original_sign_update)

        self.stub_signature_verifier()
        fake_bin = self.root / "fake-shasum-bin"
        fake_bin.mkdir()
        write_executable(
            fake_bin / "shasum",
            f"#!/bin/sh\necho 'STDOUT-{marker}'\necho 'STDERR-{marker}' >&2\nexit 1\n",
        )
        self.assert_verification_fails_in_modes(
            None, "Checksums do not match", ("downloaded",),
            hidden=marker, env=env_with_path(fake_bin, self.root / "fake-swift-bin"),
        )

    def test_malformed_signature_fails_before_invoking_external_verifier(self):
        verifier_ran = self.root / "sign-update-ran"
        write_executable(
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
        for mode, directory, arguments in self.artifact_modes():
            cases = malformed_signatures if mode == "local" else malformed_signatures[:1]
            for label, bad_signature in cases:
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


FAKE_APP_SCRIPT = r'''#!/usr/bin/env python3
import fcntl
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

home = Path(os.environ["HOME"])
data_dir_env = os.environ.get("KONTEXT_DATA_DIR", "")
support_dir = Path(data_dir_env) if data_dir_env else (home / "Library/Application Support/Kontext")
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
if data_dir_env:
    (state / "data_dir.path").write_text(data_dir_env)
log("launch {} {} skip_registration={} data_dir={}".format(
    count, scenario, os.environ.get("KONTEXT_SMOKE_SKIP_REGISTRATION", ""), data_dir_env))
if count == 1:
    (state / "primary.pid").write_text("{}\n".format(os.getpid()))
elif count == 2:
    (state / "second.pid").write_text("{}\n".format(os.getpid()))

if scenario == "concurrent_foreign" and count == 1:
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
    # Keep primary alive briefly after the foreign holder takes the lock so the
    # lock-wait loop is guaranteed to poll while both processes exist.
    time.sleep(0.25)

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

FAKE_URL_DISPATCHER_SCRIPT = r'''#!/usr/bin/env python3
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
count_file = state / "dispatch.count"
dispatch_count = int(count_file.read_text().strip()) + 1 if count_file.exists() else 1
count_file.write_text(str(dispatch_count))
log("dispatch_target {}".format(target_app))
log("dispatch {}".format(parsed.scheme + "://" + parsed.netloc))


def maybe_kill_primary():
    kill_on = os.environ.get("FAKE_DISPATCHER_KILL_PRIMARY_ON")
    if kill_on and int(kill_on) == dispatch_count:
        primary_pid_file = state / "primary.pid"
        if primary_pid_file.exists():
            os.kill(int(primary_pid_file.read_text().strip()), 9)
            log("primary_killed_on_dispatch {}".format(dispatch_count))


if parsed.scheme != "kontext" or parsed.netloc != "run":
    maybe_kill_primary()
    sys.exit(0)
data_dir_file = state / "data_dir.path"
if data_dir_file.exists():
    token_path = Path(data_dir_file.read_text().strip()) / "ipc.token"
else:
    token_path = home / "Library/Application Support/Kontext/ipc.token"
token = token_path.read_text().strip() if token_path.exists() else ""
supplied = query.get("token", [""])[0]
if (not token or supplied != token) and os.environ.get("FAKE_DISPATCHER_IGNORE_TOKEN") != "1":
    log("open_rejected")
    maybe_kill_primary()
    sys.exit(0)
if query.get("action", [""])[0] != "createFile":
    log("open_ignored")
    maybe_kill_primary()
    sys.exit(0)
target = query.get("target", [""])[0]
if not target or not os.path.isdir(target):
    log("open_missing_target")
    maybe_kill_primary()
    sys.exit(0)
extension = "md" if query.get("template", [""])[0] == "md" else "txt"
copies = 2 if (dispatch_count == 1 and os.environ.get("FAKE_DISPATCHER_DUPLICATE_FIRST") == "1") else 1
for _ in range(copies):
    index = 1
    while True:
        name = "Untitled.{}".format(extension) if index == 1 else "Untitled {}.{}".format(index, extension)
        candidate = Path(target) / name
        if not candidate.exists():
            candidate.write_text("")
            log("open_created {}".format(name))
            break
        index += 1
maybe_kill_primary()
sys.exit(0)
'''

FAKE_SWIFTC_SCRIPT = f'''#!/usr/bin/env python3
import os
from pathlib import Path
import sys

state = Path(os.environ["FAKE_APP_STATE"])
DISPATCHER_BODY = {FAKE_URL_DISPATCHER_SCRIPT!r}


def log(message):
    with open(state / "events.log", "a") as handle:
        handle.write("{{}} {{}}\\n".format(os.getpid(), message))


if len(sys.argv) != 4 or sys.argv[2] != "-o":
    log("swiftc_bad_args {{}}".format(sys.argv[1:]))
    sys.exit(2)

source_path = Path(sys.argv[1])
output_path = Path(sys.argv[3])
script_text = source_path.read_text()
if "NSWorkspace.shared.open" not in script_text or "withApplicationAt:" not in script_text:
    log("dispatch_unexpected_script")
    sys.exit(1)

token_fixture = state / "fixture.token"
marker = token_fixture.read_text().strip() if token_fixture.exists() else ""
if marker:
    if marker in script_text:
        log("token_leaked_in_script")
        sys.exit(1)
    if any(marker in arg for arg in sys.argv):
        log("token_leaked_in_argv")
        sys.exit(1)
    if any(marker in k or marker in v for k, v in os.environ.items()):
        log("token_leaked_in_env")
        sys.exit(1)

count_file = state / "swiftc.count"
compile_count = int(count_file.read_text().strip()) + 1 if count_file.exists() else 1
count_file.write_text(str(compile_count))
log("swiftc_compile {{}}".format(source_path.name))
output_path.write_text(DISPATCHER_BODY)
os.chmod(output_path, 0o755)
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
    if [ "${FAKE_PLUGINKIT_STALE_AFTER_REMOVE:-0}" != "1" ]; then
      rm -f "$state/pluginkit.added"
    fi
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
    if [ "${FAKE_PLUGINKIT_ONLY_BACKUP_PATH:-0}" = "1" ] && [ -f "$state/pluginkit.added" ]; then
      added="$(cat "$state/pluginkit.added")"
      printf '+    %s(26.11.22.1)\t00000000-0000-0000-0000-000000000001\t2026-11-22 00:00:00 +0000\t%s.bak\n' "$id" "$added"
    elif [ -f "$state/pluginkit.added" ]; then
      added="$(cat "$state/pluginkit.added")"
      if [ "${FAKE_PLUGINKIT_EXTRA_BACKUP_PATH:-0}" = "1" ]; then
        printf '+    %s(26.11.22.1)\t00000000-0000-0000-0000-000000000001\t2026-11-22 00:00:00 +0000\t%s.bak\n' "$id" "$added"
      fi
      printf '+   %s(26.11.22.1) %s\n' "$id" "$added"
    elif [ "${FAKE_PLUGINKIT_EXTRA_BACKUP_PATH:-0}" = "1" ] && [ -n "${FAKE_PLUGINKIT_BACKUP_PATH:-}" ]; then
      printf '+    %s(26.11.22.1)\t00000000-0000-0000-0000-000000000001\t2026-11-22 00:00:00 +0000\t%s.bak\n' "$id" "$FAKE_PLUGINKIT_BACKUP_PATH"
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
        write_source_resources(self.root)
        self.entitlements_file = self.root / "entitlements.plist"
        write_plist(self.entitlements_file, ENTITLEMENTS)
        self.autoupdate_entitlements_file = self.root / "autoupdate-entitlements.plist"
        write_plist(self.autoupdate_entitlements_file, SPARKLE_AUTOUPDATE_ENTITLEMENTS)

        self.bin = self.root / "bin"
        self.bin.mkdir()
        write_executable(self.bin / "codesign", '''#!/bin/sh
target=
for arg in "$@"; do target="$arg"; done
case " $* " in
  *" --entitlements "*)
    case "$target" in
      *Autoupdate) cat "$FAKE_AUTOUPDATE_ENTITLEMENTS_FILE" ;;
      *) cat "$FAKE_ENTITLEMENTS_FILE" ;;
    esac
    ;;
  *" -dv "*) echo "CodeDirectory v=20500 size=518 flags=0x10002(adhoc,runtime) hashes=5+7 location=embedded" >&2 ;;
esac
exit 0
''')
        write_executable(self.bin / "lipo", "#!/bin/sh\necho arm64\n")
        write_executable(self.bin / "nm", "#!/bin/sh\necho _NSExtensionMain\n")
        write_executable(self.bin / "open", '''#!/bin/sh
echo "unexpected_open_called" >> "$FAKE_APP_STATE/events.log"
exit 1
''')
        write_executable(self.bin / "swift", '''#!/bin/sh
echo "unexpected_swift_called $*" >> "$FAKE_APP_STATE/events.log"
exit 1
''')
        write_executable(self.bin / "swiftc", FAKE_SWIFTC_SCRIPT)
        write_executable(self.bin / "otool", '''#!/bin/sh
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
        write_executable(self.bin / "pluginkit", FAKE_PLUGINKIT_SCRIPT)
        write_executable(self.bin / "lsregister", '''#!/bin/sh
echo "lsregister $*" >> "$FAKE_APP_STATE/events.log"
exit 0
''')
        self.state = self.root / "state"
        self.state.mkdir()
        self.addCleanup(self.cleanup_fixture_processes)

        self.app = self.root / "Path With Spaces/Kontext.app"
        contents = self.app / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        for helper in ("Downloader.xpc", "Installer.xpc"):
            (self.app / SPARKLE_FRAMEWORK / "Versions/B/XPCServices" / helper).mkdir(parents=True)
        updater_contents = self.app / SPARKLE_FRAMEWORK / "Versions/B/Updater.app/Contents/MacOS"
        updater_contents.mkdir(parents=True)
        write_executable(updater_contents / "Updater", "#!/bin/sh\nexit 0\n")
        write_executable(
            self.app / SPARKLE_FRAMEWORK / "Versions/B/Autoupdate", "#!/bin/sh\nexit 0\n"
        )
        write_localizations(contents / "Resources", "host")
        (contents / "Resources/Kontext.icns").write_bytes(b"fixture icon")
        write_plist(contents / "Info.plist", host_plist())
        write_executable(contents / "MacOS/Kontext", FAKE_APP_SCRIPT)

        extension_contents = self.app / EXTENSION / "Contents"
        (extension_contents / "MacOS").mkdir(parents=True)
        write_localizations(extension_contents / "Resources", "extension")
        write_plist(extension_contents / "Info.plist", extension_plist())
        write_executable(
            extension_contents / "MacOS/KontextFinderSync", "#!/bin/sh\nexit 0\n"
        )
        self.lock_path = (
            self.home / "Library/Application Support/Kontext"
            / "dev.gotacat.Kontext.instance.lock"
        )

    def run_smoke(self, scenario, extra_env=None, app_path=None):
        env = env_with_path(
            self.bin,
            HOME=self.home,
            TMPDIR=self.tmpdir,
            KONTEXT_SMOKE_STATIC_ONLY="0",
            FAKE_APP_SCENARIO=scenario,
            FAKE_APP_STATE=self.state,
            FAKE_ENTITLEMENTS_FILE=self.entitlements_file,
            FAKE_AUTOUPDATE_ENTITLEMENTS_FILE=self.autoupdate_entitlements_file,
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

    def wait_for_path(self, path, timeout=5):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if path.exists():
                return True
            time.sleep(0.02)
        return path.exists()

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
        self.assertNotIn("token_leaked_in_script", events)
        self.assertNotIn("token_leaked_in_argv", events)
        self.assertNotIn("token_leaked_in_env", events)
        self.assertNotIn("unexpected_open_called", events)
        self.assertNotIn("unexpected_swift_called", events)
        self.assertEqual((self.state / "swiftc.count").read_text().strip(), "1")
        self.assertEqual((self.state / "dispatch.count").read_text().strip(), "3")
        self.assertIn(f"dispatch_target {self.app.resolve()}", events)
        self.assertIn("launch 1 normal skip_registration=1", events)
        self.assertIn("primary_claimed", events)
        self.assertIn("launch 2 normal skip_registration=1", events)
        self.assertIn("secondary_exit", events)
        data_dir_text = (self.state / "data_dir.path").read_text().strip()
        self.assertTrue(data_dir_text.startswith(str(self.tmpdir.resolve())))
        self.assertIn(f"launch 1 normal skip_registration=1 data_dir={data_dir_text}", events)
        self.assertIn(f"launch 2 normal skip_registration=1 data_dir={data_dir_text}", events)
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
        self.assertNotIn("token_leaked_in_script", events)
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
                self.assertEqual(list(self.tmpdir.iterdir()), [])

    def test_smoke_test_succeeds_while_real_session_lock_is_held(self):
        self.lock_path.parent.mkdir(parents=True, exist_ok=True)
        descriptor = os.open(self.lock_path, os.O_CREAT | os.O_RDWR, 0o600)
        self.addCleanup(os.close, descriptor)
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)

        result = self.run_smoke("normal")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"Smoke test passed: {self.app.resolve()}", result.stdout)
        self.assertFalse((self.lock_path.parent / "ipc.token").exists())
        self.assertEqual(list(self.tmpdir.iterdir()), [])
        probe = os.open(self.lock_path, os.O_RDWR)
        self.addCleanup(os.close, probe)
        with self.assertRaises(BlockingIOError):
            fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_smoke_test_rejects_duplicate_file_creation_on_first_dispatch(self):
        result = self.run_smoke(
            "normal", extra_env={"FAKE_DISPATCHER_DUPLICATE_FIRST": "1"}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Smoke create directory after first createFile", result.stderr)
        self.assertIn("Untitled 2.md", result.stderr)
        self.assertTrue(self.wait_not_running(self.read_pid("primary.pid")))

    def test_smoke_test_rejects_primary_exit_after_url_dispatch(self):
        for label, dispatch_num in (("after-first-create", "1"), ("after-bad-token", "3")):
            with self.subTest(point=label):
                for entry in list(self.state.iterdir()):
                    entry.unlink()
                result = self.run_smoke(
                    "normal", extra_env={"FAKE_DISPATCHER_KILL_PRIMARY_ON": dispatch_num}
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Application exited while handling a kontext URL", result.stderr)
                self.assertTrue(self.wait_not_running(self.read_pid("primary.pid")))

    def test_smoke_test_rejects_bad_token_file_creation_and_stale_pluginkit_registration(self):
        result = self.run_smoke(
            "normal", extra_env={"FAKE_DISPATCHER_IGNORE_TOKEN": "1"}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("invalid token created a file", result.stderr)
        self.assertTrue(self.wait_not_running(self.read_pid("primary.pid")))

        for entry in list(self.state.iterdir()):
            entry.unlink()
        stale_result = self.run_smoke(
            "normal", extra_env={"FAKE_PLUGINKIT_STALE_AFTER_REMOVE": "1"}
        )
        self.assertNotEqual(stale_result.returncode, 0)
        self.assertIn("Stale Finder extension registration remains in pluginkit", stale_result.stderr)
        self.assertTrue(self.wait_not_running(self.read_pid("primary.pid")))

    def test_smoke_test_pluginkit_uses_exact_path_matching(self):
        only_backup = self.run_smoke(
            "normal", extra_env={"FAKE_PLUGINKIT_ONLY_BACKUP_PATH": "1"}
        )
        self.assertNotEqual(only_backup.returncode, 0)
        self.assertIn("pluginkit does not list the staged Finder extension", only_backup.stderr)
        self.assertTrue(self.wait_not_running(self.read_pid("primary.pid")))

        for entry in list(self.state.iterdir()):
            entry.unlink()
        appex_path = self.app.resolve() / EXTENSION
        with_backup = self.run_smoke(
            "normal",
            extra_env={
                "FAKE_PLUGINKIT_EXTRA_BACKUP_PATH": "1",
                "FAKE_PLUGINKIT_BACKUP_PATH": str(appex_path),
            },
        )
        self.assertEqual(with_backup.returncode, 0, with_backup.stdout + with_backup.stderr)
        self.assertIn(f"Smoke test passed: {self.app.resolve()}", with_backup.stdout)
        self.assertEqual(list(self.tmpdir.iterdir()), [])
        self.assertTrue(self.wait_not_running(self.read_pid("primary.pid")))

    def test_concurrent_foreign_launch_is_never_signaled(self):
        result = self.run_smoke("concurrent_foreign")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Application exited during smoke test", result.stderr)
        foreign_pid = self.read_pid("foreign.pid")
        self.assertTrue(self.process_running(foreign_pid))
        self.assertFalse((self.state / "second.pid").exists())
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
        write_executable(ps_wrapper, '''#!/usr/bin/env python3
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
        self.assertTrue(self.wait_for_path(self.state / "primary.pid"))
        primary_pid = self.read_pid("primary.pid")
        self.assertTrue(self.process_running(primary_pid))
        self.assertFalse((self.state / "signal.marker").exists())


_WORKER_SETUP_CLASSES = {}


def _teardown_worker_class(cls):
    try:
        cls.tearDownClass()
    finally:
        cls.doClassCleanups()


def _ensure_worker_class_setup(cls):
    cached = _WORKER_SETUP_CLASSES.get(cls)
    if cached is not None:
        return cached
    try:
        cls.setUpClass()
    except unittest.SkipTest as error:
        cls.doClassCleanups()
        cached = ("skip", str(error))
    except BaseException:
        import traceback
        cls.doClassCleanups()
        cached = ("error", traceback.format_exc())
    else:
        atexit.register(_teardown_worker_class, cls)
        cached = ("ok", None)
    _WORKER_SETUP_CLASSES[cls] = cached
    return cached


class _SubTestProxy:
    def __init__(self, description):
        self._description = description

    def __str__(self):
        return self._description

    def shortDescription(self):
        return None


class _CapturedTestResult(unittest.TestResult):
    def __init__(self, *, buffer=False, tb_locals=False):
        super().__init__()
        self.buffer = buffer
        self.tb_locals = tb_locals
        self.events = []

    def addSuccess(self, test):
        super().addSuccess(test)
        self.events.append(("success", None, None))

    def addFailure(self, test, err):
        self.events.append(("failure", None, self._exc_info_to_string(err, test)))
        super().addFailure(test, err)

    def addError(self, test, err):
        self.events.append(("error", None, self._exc_info_to_string(err, test)))
        super().addError(test, err)

    def addSkip(self, test, reason):
        super().addSkip(test, reason)
        self.events.append(("skip", reason, None))

    def addExpectedFailure(self, test, err):
        self.events.append(("expected_failure", None, self._exc_info_to_string(err, test)))
        super().addExpectedFailure(test, err)

    def addUnexpectedSuccess(self, test):
        super().addUnexpectedSuccess(test)
        self.events.append(("unexpected_success", None, None))

    def addSubTest(self, test, subtest, err):
        if err is not None:
            kind = "failure" if issubclass(err[0], test.failureException) else "error"
            self.events.append((
                f"subtest_{kind}",
                str(subtest),
                self._exc_info_to_string(err, test),
            ))
        super().addSubTest(test, subtest, err)


def _run_test_in_worker(test_id, *, buffer=False, tb_locals=False, failfast=False):
    cls_name, method_name = test_id.split(".", 1)
    cls = globals()[cls_name]
    case = cls(method_name)
    started = time.perf_counter()
    status, detail = _ensure_worker_class_setup(cls)
    result = _CapturedTestResult(buffer=buffer, tb_locals=tb_locals)
    result.failfast = failfast
    if status == "skip":
        result.startTest(case)
        result.addSkip(case, detail)
        result.stopTest(case)
    elif status == "error":
        result.startTest(case)
        result.events.append(("error", None, detail))
        result.stopTest(case)
    else:
        case.run(result)
    return test_id, time.perf_counter() - started, result.events


def _iter_tests(suite):
    for item in suite:
        if isinstance(item, unittest.BaseTestSuite):
            yield from _iter_tests(item)
        else:
            yield item


def _replay_test_result(result, case, elapsed, events):
    result.startTest(case)
    for kind, detail, tb_text in events:
        if kind == "success":
            result.addSuccess(case)
        elif kind == "skip":
            result.addSkip(case, detail)
        elif kind == "unexpected_success":
            result.addUnexpectedSuccess(case)
        elif kind == "expected_failure":
            result.expectedFailures.append((case, tb_text))
            if result.showAll:
                result.stream.writeln("expected failure")
            elif result.dots:
                result.stream.write("x")
                result.stream.flush()
        elif kind in ("failure", "subtest_failure"):
            target = case if kind == "failure" else _SubTestProxy(detail)
            result.failures.append((target, tb_text))
            if result.showAll:
                result.stream.writeln("FAIL")
            elif result.dots:
                result.stream.write("F")
                result.stream.flush()
        elif kind in ("error", "subtest_error"):
            target = case if kind == "error" else _SubTestProxy(detail)
            result.errors.append((target, tb_text))
            if result.showAll:
                result.stream.writeln("ERROR")
            elif result.dots:
                result.stream.write("E")
                result.stream.flush()
    if hasattr(result, "collectedDurations"):
        result.collectedDurations.append((str(case), elapsed))
    result.stopTest(case)


class _ParallelSuite:
    def __init__(self, work_items, *, workers, buffer, tb_locals, failfast):
        self._work_items = work_items
        self._workers = workers
        self._buffer = buffer
        self._tb_locals = tb_locals
        self._failfast = failfast

    def __call__(self, result):
        context = multiprocessing.get_context("spawn")
        with concurrent.futures.ProcessPoolExecutor(
            max_workers=min(self._workers, len(self._work_items)),
            mp_context=context,
        ) as executor:
            futures = {
                executor.submit(
                    _run_test_in_worker,
                    test_id,
                    buffer=self._buffer,
                    tb_locals=self._tb_locals,
                    failfast=self._failfast,
                ): case
                for test_id, case in self._work_items
            }
            try:
                for future in concurrent.futures.as_completed(futures):
                    case = futures[future]
                    _, elapsed, events = future.result()
                    _replay_test_result(result, case, elapsed, events)
                    if self._failfast and any(
                        kind in ("failure", "error", "subtest_failure", "subtest_error")
                        for kind, _, _ in events
                    ):
                        result.shouldStop = True
                    if result.shouldStop:
                        for pending in futures:
                            pending.cancel()
                        break
            except BaseException:
                for pending in futures:
                    pending.cancel()
                raise


class _ParallelTextTestRunner(unittest.TextTestRunner):
    workers = 1

    def run(self, test):
        tests = list(_iter_tests(test))
        runnable = (
            self.workers > 1
            and len(tests) > 1
            and all(
                isinstance(case, unittest.TestCase)
                and type(case).__name__ in globals()
                for case in tests
            )
        )
        if not runnable:
            return super().run(test)

        # Schedule SmokeTestScriptTests first so the 5s timeout test never lands in the tail.
        work_items = sorted(
            ((f"{type(case).__name__}.{case._testMethodName}", case) for case in tests),
            key=lambda item: 0 if type(item[1]) is SmokeTestScriptTests else 1,
        )
        return super().run(_ParallelSuite(
            work_items,
            workers=self.workers,
            buffer=self.buffer,
            tb_locals=self.tb_locals,
            failfast=self.failfast,
        ))


def _resolve_worker_count():
    raw = os.environ.get("KONTEXT_TEST_WORKERS", "").strip()
    if not raw:
        return min(4, os.cpu_count() or 1)
    try:
        value = int(raw)
    except ValueError:
        raise SystemExit(f"KONTEXT_TEST_WORKERS must be a positive integer, got: {raw!r}")
    if value < 1:
        raise SystemExit(f"KONTEXT_TEST_WORKERS must be a positive integer, got: {raw!r}")
    return value


if __name__ == "__main__":
    class _ConfiguredRunner(_ParallelTextTestRunner):
        workers = _resolve_worker_count()

    unittest.main(testRunner=_ConfiguredRunner)
