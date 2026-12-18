#!/bin/zsh

set -euo pipefail

repo_root=${0:A:h:h}
cd "$repo_root"

swift build -c release
bin_path=$(swift build -c release --show-bin-path)
executable_path="$bin_path/Kontext"
extension_executable_path="$bin_path/KontextFinderSync"
sparkle_framework_path="$bin_path/Sparkle.framework"
info_plist_path="$repo_root/Sources/Kontext/Resources/Kontext-Info.plist"
extension_info_plist_path="$repo_root/Sources/KontextFinderSync/Resources/KontextFinderSync-Info.plist"
extension_entitlements_path="$repo_root/Sources/KontextFinderSync/Resources/KontextFinderSync.entitlements"
app_path="$repo_root/dist/Kontext.app"
staging_root=$(mktemp -d "${TMPDIR:-/tmp}/kontext-package.XXXXXX")
staging_app="$staging_root/Kontext.app"
staging_appex="$staging_app/Contents/PlugIns/KontextFinderSync.appex"
staged_sparkle="$staging_app/Contents/Frameworks/Sparkle.framework"

cleanup() {
  rm -rf "$staging_root"
}
trap cleanup EXIT

[[ -x "$executable_path" ]] || {
  print -u2 "Release executable is missing: $executable_path"
  exit 1
}
[[ -x "$extension_executable_path" ]] || {
  print -u2 "FinderSync extension executable is missing: $extension_executable_path"
  exit 1
}
[[ -d "$sparkle_framework_path" ]] || {
  print -u2 "Sparkle.framework is missing: $sparkle_framework_path"
  exit 1
}

install -d "$staging_app/Contents/MacOS" "$staging_app/Contents/Resources" \
  "$staging_app/Contents/Frameworks" "$staging_app/Contents/PlugIns" \
  "$staging_appex/Contents/MacOS" "$staging_appex/Contents/Resources"

# ditto keeps the framework's symlinks and sealed resources intact; a copy that
# follows symlinks breaks its code signature.
ditto "$sparkle_framework_path" "$staged_sparkle"
install -m 755 "$executable_path" "$staging_app/Contents/MacOS/Kontext"
install -m 755 "$extension_executable_path" \
  "$staging_appex/Contents/MacOS/KontextFinderSync"

# Sparkle is distributed as universal binaries while this application is built
# for one architecture (Apple Silicon, arm64). Keep only the slice the
# application can load, so the update machinery carries no foreign code.
app_architectures=$(lipo -archs "$staging_app/Contents/MacOS/Kontext")
if [[ "$app_architectures" != *" "* ]]; then
  while IFS= read -r -d '' binary; do
    binary_architectures=$(lipo -archs "$binary" 2>/dev/null) || continue
    [[ "$binary_architectures" == *" "* ]] || continue
    [[ "$binary_architectures" == *"$app_architectures"* ]] || {
      print -u2 "No $app_architectures slice in $binary"
      exit 1
    }
    lipo "$binary" -thin "$app_architectures" -output "$binary.thin"
    install -m 755 "$binary.thin" "$binary"
    rm -f "$binary.thin"
  done < <(python3 - "$staged_sparkle" <<'PY'
import os
import sys

FAT_MAGICS = {
    b"\xca\xfe\xba\xbe",
    b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf",
    b"\xbf\xba\xfe\xca",
}

for root, _, files in os.walk(sys.argv[1]):
    for name in files:
        path = os.path.join(root, name)
        if os.path.islink(path):
            continue
        try:
            with open(path, "rb") as handle:
                magic = handle.read(4)
        except OSError:
            continue
        if magic in FAT_MAGICS:
            sys.stdout.buffer.write(path.encode("utf-8") + b"\0")
PY
  )
fi

rm -rf "$staged_sparkle/Versions/B/Headers" \
  "$staged_sparkle/Versions/B/PrivateHeaders" \
  "$staged_sparkle/Versions/B/Modules"
rm -f "$staged_sparkle/Headers" "$staged_sparkle/PrivateHeaders" \
  "$staged_sparkle/Modules"

strip -x "$staging_app/Contents/MacOS/Kontext"
strip -x "$staging_appex/Contents/MacOS/KontextFinderSync"

install -m 644 "$info_plist_path" "$staging_app/Contents/Info.plist"
install -m 644 "$repo_root/Sources/Kontext/Resources/Kontext.icns" \
  "$staging_app/Contents/Resources/Kontext.icns"
ditto "$repo_root/Sources/Kontext/Resources/ru.lproj" \
  "$staging_app/Contents/Resources/ru.lproj"
ditto "$repo_root/Sources/Kontext/Resources/en.lproj" \
  "$staging_app/Contents/Resources/en.lproj"

install -m 644 "$extension_info_plist_path" "$staging_appex/Contents/Info.plist"
ditto "$repo_root/Sources/KontextFinderSync/Resources/ru.lproj" \
  "$staging_appex/Contents/Resources/ru.lproj"
ditto "$repo_root/Sources/KontextFinderSync/Resources/en.lproj" \
  "$staging_appex/Contents/Resources/en.lproj"

# Sign inner-to-outer and never pass --deep: a deep sign of the outer bundle
# would re-sign the extension and overwrite its sandbox entitlements.
# Preserve the hardened runtime flag shipped by upstream Sparkle helpers.
while IFS= read -r -d '' nested_bundle; do
  codesign --force --sign - --timestamp=none --options runtime "$nested_bundle"
done < <(find "$staged_sparkle/Versions/B/XPCServices" -mindepth 1 -maxdepth 1 -type d -name '*.xpc' -print0 2>/dev/null)
if [[ -d "$staged_sparkle/Versions/B/Updater.app" ]]; then
  codesign --force --sign - --timestamp=none --options runtime "$staged_sparkle/Versions/B/Updater.app"
fi
if [[ -f "$staged_sparkle/Versions/B/Autoupdate" ]]; then
  codesign --force --sign - --timestamp=none --options runtime "$staged_sparkle/Versions/B/Autoupdate"
fi
codesign --force --sign - --timestamp=none "$staged_sparkle"

codesign --force --sign - --timestamp=none \
  --entitlements "$extension_entitlements_path" \
  "$staging_appex"
codesign --force --sign - --timestamp=none "$staging_app"
codesign --verify --deep --strict --verbose=2 "$staging_app"

plutil -lint "$staging_app/Contents/Info.plist"
plutil -lint "$staging_appex/Contents/Info.plist"
KONTEXT_SMOKE_STATIC_ONLY=1 "$repo_root/scripts/smoke-test-app.sh" "$staging_app"

install -d "$repo_root/dist"
rm -rf "$app_path"
mv "$staging_app" "$app_path"

print "Packaged $app_path"
