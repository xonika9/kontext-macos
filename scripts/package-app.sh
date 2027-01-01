#!/bin/zsh

set -euo pipefail

source "${0:A:h}/release-metadata.sh"
cd "$release_repo_root"

swift build -c release
bin_path=$(swift build -c release --show-bin-path)
executable_path="$bin_path/Kontext"
extension_executable_path="$bin_path/KontextFinderSync"
sparkle_framework_path="$bin_path/Sparkle.framework"
extension_entitlements_path="$release_repo_root/Sources/KontextFinderSync/Resources/KontextFinderSync.entitlements"
dist_dir=${app_path:h}
install -d "$dist_dir"
staging_root=$(mktemp -d "$dist_dir/.kontext-package.XXXXXX")
staging_app="$staging_root/Kontext.app"
staging_appex="$staging_app/Contents/PlugIns/KontextFinderSync.appex"
staged_sparkle="$staging_app/Contents/Frameworks/Sparkle.framework"
backup_root=
backup_app=
swapped=0

cleanup() {
  if [[ -n "$staging_root" && ( -e "$staging_root" || -L "$staging_root" ) ]]; then
    rm -rf "$staging_root"
  fi
  if (( ! swapped )) && [[ -n "$backup_app" && ( -e "$backup_app" || -L "$backup_app" ) && ! -e "$app_path" && ! -L "$app_path" ]]; then
    mv "$backup_app" "$app_path" || true
  fi
  if [[ -n "$backup_root" && ( -e "$backup_root" || -L "$backup_root" ) ]]; then
    if (( swapped )) || [[ ! -e "$backup_app" && ! -L "$backup_app" ]]; then
      rm -rf "$backup_root"
    fi
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

validate_sparkle_and_list_macho() {
  python3 - "$1" "$2" <<'PY'
import os
import stat
import sys

sparkle_root, output_path = sys.argv[1:3]
MACHO_MAGICS = {
    b"\xfe\xed\xfa\xce",
    b"\xfe\xed\xfa\xcf",
    b"\xce\xfa\xed\xfe",
    b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe",
    b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf",
    b"\xbf\xba\xfe\xca",
}


def reject(message):
    print(message, file=sys.stderr)
    sys.exit(1)


def on_walk_error(error):
    failed_path = getattr(error, "filename", None) or sparkle_root
    rel = os.path.relpath(failed_path, sparkle_root)
    reject(f"Could not traverse Sparkle.framework directory {rel}: {error}")


macho_paths = []
for root, dirs, files in os.walk(sparkle_root, followlinks=False, onerror=on_walk_error):
    for name in sorted(dirs):
        full = os.path.join(root, name)
        rel = os.path.relpath(full, sparkle_root)
        try:
            entry_stat = os.lstat(full)
        except OSError as error:
            reject(f"Could not stat Sparkle.framework entry {rel}: {error}")
        mode = entry_stat.st_mode
        if not stat.S_ISLNK(mode) and not stat.S_ISDIR(mode):
            reject(f"Sparkle.framework contains unexpected special file: {rel}")
    for name in sorted(files):
        full = os.path.join(root, name)
        rel = os.path.relpath(full, sparkle_root)
        try:
            entry_stat = os.lstat(full)
        except OSError as error:
            reject(f"Could not stat Sparkle.framework entry {rel}: {error}")
        mode = entry_stat.st_mode
        if stat.S_ISLNK(mode):
            continue
        if not stat.S_ISREG(mode):
            reject(f"Sparkle.framework contains unexpected special file: {rel}")
        fd = None
        try:
            fd = os.open(full, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                reject(f"Sparkle.framework contains unexpected special file: {rel}")
            with os.fdopen(fd, "rb") as handle:
                fd = None
                magic = handle.read(4)
        except OSError as error:
            reject(f"Could not read Sparkle.framework file header {rel}: {error}")
        finally:
            if fd is not None:
                os.close(fd)
        if magic in MACHO_MAGICS:
            macho_paths.append(rel)

with open(output_path, "wb") as handle:
    for path in macho_paths:
        handle.write(path.encode("utf-8") + b"\0")
PY
}

sign_bundle() {
  codesign --force --sign - --timestamp=none "$@"
}

[[ -x "$executable_path" ]] \
  || fail "Release executable is missing: $executable_path"
[[ -x "$extension_executable_path" ]] \
  || fail "FinderSync extension executable is missing: $extension_executable_path"
[[ -d "$sparkle_framework_path" ]] \
  || fail "Sparkle.framework is missing: $sparkle_framework_path"

install -d "$staging_app/Contents/MacOS" "$staging_app/Contents/Resources" \
  "$staging_app/Contents/Frameworks" "$staging_app/Contents/PlugIns" \
  "$staging_appex/Contents/MacOS" "$staging_appex/Contents/Resources"

sparkle_macho_file="$staging_root/sparkle-macho.list"
validate_sparkle_and_list_macho "$sparkle_framework_path" "$sparkle_macho_file"
ditto "$sparkle_framework_path" "$staged_sparkle"
install -m 755 "$executable_path" "$staging_app/Contents/MacOS/Kontext"
install -m 755 "$extension_executable_path" \
  "$staging_appex/Contents/MacOS/KontextFinderSync"

app_architectures=$(lipo -archs "$staging_app/Contents/MacOS/Kontext" 2>/dev/null) \
  || fail "Could not inspect Mach-O architectures in $staging_app/Contents/MacOS/Kontext"
[[ "$app_architectures" == "arm64" ]] \
  || fail "Release executable must be arm64 only, got: ${app_architectures:-<empty>}"

while IFS= read -r -d '' relative_binary; do
  binary="$staged_sparkle/$relative_binary"
  binary_architectures=$(lipo -archs "$binary" 2>/dev/null) \
    || fail "Could not inspect Mach-O architectures in $binary"
  binary_arch_list=(${=binary_architectures})
  (( ${#binary_arch_list[@]} > 0 )) \
    || fail "lipo returned empty architecture list for $binary"
  if (( ${#binary_arch_list[@]} == 1 )); then
    [[ "${binary_arch_list[1]}" == "$app_architectures" ]] \
      || fail "Unexpected architecture in $binary: expected $app_architectures, got $binary_architectures"
    continue
  fi
  (( ${binary_arch_list[(Ie)$app_architectures]} > 0 )) \
    || fail "No $app_architectures slice in $binary ($binary_architectures)"
  lipo "$binary" -thin "$app_architectures" -output "$binary.thin"
  install -m 755 "$binary.thin" "$binary"
  rm -f "$binary.thin"
done < "$sparkle_macho_file"

rm -rf "$staged_sparkle/Versions/B/Headers" \
  "$staged_sparkle/Versions/B/PrivateHeaders" \
  "$staged_sparkle/Versions/B/Modules"
rm -f "$staged_sparkle/Headers" "$staged_sparkle/PrivateHeaders" \
  "$staged_sparkle/Modules"

strip -x "$staging_app/Contents/MacOS/Kontext"
strip -x "$staging_appex/Contents/MacOS/KontextFinderSync"

install -m 644 "$info_plist_path" "$staging_app/Contents/Info.plist"
install -m 644 "$release_repo_root/Sources/Kontext/Resources/Kontext.icns" \
  "$staging_app/Contents/Resources/Kontext.icns"
for language in ru en; do
  install -d "$staging_app/Contents/Resources/$language.lproj"
  install -m 644 \
    "$release_repo_root/Sources/Kontext/Resources/$language.lproj/Localizable.strings" \
    "$staging_app/Contents/Resources/$language.lproj/Localizable.strings"
done

install -m 644 "$extension_info_plist_path" "$staging_appex/Contents/Info.plist"
for language in ru en; do
  install -d "$staging_appex/Contents/Resources/$language.lproj"
  install -m 644 \
    "$release_repo_root/Sources/KontextFinderSync/Resources/$language.lproj/Localizable.strings" \
    "$staging_appex/Contents/Resources/$language.lproj/Localizable.strings"
done

# Sign inner-to-outer and never pass --deep: a deep sign of the outer bundle
# would re-sign the extension and overwrite its sandbox entitlements.
while IFS= read -r -d '' nested_bundle; do
  sign_bundle --options runtime --preserve-metadata=entitlements "$nested_bundle"
done < <(find "$staged_sparkle/Versions/B/XPCServices" -mindepth 1 -maxdepth 1 -type d -name '*.xpc' -print0 2>/dev/null)
if [[ -d "$staged_sparkle/Versions/B/Updater.app" ]]; then
  sign_bundle --options runtime --preserve-metadata=entitlements "$staged_sparkle/Versions/B/Updater.app"
fi
if [[ -f "$staged_sparkle/Versions/B/Autoupdate" ]]; then
  sign_bundle --options runtime --preserve-metadata=entitlements "$staged_sparkle/Versions/B/Autoupdate"
fi
sign_bundle "$staged_sparkle"

sign_bundle --entitlements "$extension_entitlements_path" "$staging_appex"
sign_bundle "$staging_app"
codesign --verify --deep --strict --verbose=2 "$staging_app"

plutil -lint "$staging_app/Contents/Info.plist"
plutil -lint "$staging_appex/Contents/Info.plist"
KONTEXT_SMOKE_STATIC_ONLY=1 "$release_repo_root/scripts/smoke-test-app.sh" "$staging_app"

if [[ -e "$app_path" || -L "$app_path" ]]; then
  backup_root=$(mktemp -d "$dist_dir/.kontext-backup.XXXXXX")
  backup_app="$backup_root/Kontext.app"
  mv "$app_path" "$backup_app"
  if ! mv "$staging_app" "$app_path"; then
    mv "$backup_app" "$app_path" \
      || fail "Failed to replace $app_path and could not restore previous bundle from $backup_app"
    fail "Failed to replace $app_path; restored previous bundle"
  fi
  swapped=1
  rm -rf "$backup_root"
  backup_root=
  backup_app=
else
  mv "$staging_app" "$app_path"
  swapped=1
fi

print "Packaged $app_path"
