#!/bin/zsh

set -euo pipefail

release_repo_root=${0:A:h:h}
plist_buddy=/usr/libexec/PlistBuddy
info_plist_path="$release_repo_root/Sources/Kontext/Resources/Kontext-Info.plist"
extension_info_plist_path="$release_repo_root/Sources/KontextFinderSync/Resources/KontextFinderSync-Info.plist"

fail() {
  print -u2 "$1"
  exit 1
}

display_version=$("$plist_buddy" -c "Print :CFBundleShortVersionString" "$info_plist_path")
canonical_version=$("$plist_buddy" -c "Print :CFBundleVersion" "$info_plist_path")
extension_display_version=$("$plist_buddy" -c "Print :CFBundleShortVersionString" "$extension_info_plist_path")
extension_canonical_version=$("$plist_buddy" -c "Print :CFBundleVersion" "$extension_info_plist_path")
release_tag="v$canonical_version"

feed_url=$("$plist_buddy" -c "Print :SUFeedURL" "$info_plist_path")
public_ed_key=$("$plist_buddy" -c "Print :SUPublicEDKey" "$info_plist_path")

release_repository="xonika9/kontext-macos"
release_project_url="https://github.com/$release_repository"
download_url_prefix="$release_project_url/releases/download/$release_tag/"

app_path="$release_repo_root/dist/Kontext.app"
release_dir=${KONTEXT_RELEASE_DIR:-"$release_repo_root/dist/release"}
dmg_name="Kontext-$canonical_version.dmg"
dmg_path="$release_dir/$dmg_name"
appcast_path="$release_dir/appcast.xml"
checksums_path="$release_dir/SHA256SUMS"
release_notes_path="$release_dir/RELEASE_NOTES.md"
sparkle_notes_path="$release_dir/Kontext-$canonical_version.md"

sparkle_tools="$release_repo_root/.build/artifacts/sparkle/Sparkle/bin"

require_command() {
  local tool=$1
  command -v "$tool" >/dev/null 2>&1 || fail "Required tool is missing: $tool"
}

require_sparkle_tools() {
  [[ -x "$sparkle_tools/generate_appcast" ]] || {
    print -u2 "Sparkle tools are missing: generate_appcast. Run 'swift build' first."
    exit 1
  }
  [[ -x "$sparkle_tools/sign_update" ]] || {
    print -u2 "Sparkle tools are missing: sign_update. Run 'swift build' first."
    exit 1
  }
}

require_packaged_app_version() {
  local target_app=${1:-"$app_path"}
  local host_plist="$target_app/Contents/Info.plist"
  local ext_plist="$target_app/Contents/PlugIns/KontextFinderSync.appex/Contents/Info.plist"

  [[ -d "$target_app" ]] || fail "Application bundle is missing. Run scripts/package-app.sh first."
  [[ -f "$host_plist" ]] || fail "Packaged host Info.plist is missing: $host_plist"
  [[ -f "$ext_plist" ]] || fail "Packaged FinderSync Info.plist is missing: $ext_plist"

  local host_short host_build ext_short ext_build
  host_short=$("$plist_buddy" -c "Print :CFBundleShortVersionString" "$host_plist" 2>/dev/null) \
    || fail "Packaged host Info.plist is missing CFBundleShortVersionString"
  host_build=$("$plist_buddy" -c "Print :CFBundleVersion" "$host_plist" 2>/dev/null) \
    || fail "Packaged host Info.plist is missing CFBundleVersion"
  ext_short=$("$plist_buddy" -c "Print :CFBundleShortVersionString" "$ext_plist" 2>/dev/null) \
    || fail "Packaged FinderSync Info.plist is missing CFBundleShortVersionString"
  ext_build=$("$plist_buddy" -c "Print :CFBundleVersion" "$ext_plist" 2>/dev/null) \
    || fail "Packaged FinderSync Info.plist is missing CFBundleVersion"

  [[ "$host_short" == "$display_version" ]] \
    || fail "Packaged host CFBundleShortVersionString $host_short does not match $display_version. Run scripts/package-app.sh first."
  [[ "$host_build" == "$canonical_version" ]] \
    || fail "Packaged host CFBundleVersion $host_build does not match $canonical_version. Run scripts/package-app.sh first."
  [[ "$ext_short" == "$display_version" ]] \
    || fail "Packaged FinderSync CFBundleShortVersionString $ext_short does not match $display_version. Run scripts/package-app.sh first."
  [[ "$ext_build" == "$canonical_version" ]] \
    || fail "Packaged FinderSync CFBundleVersion $ext_build does not match $canonical_version. Run scripts/package-app.sh first."
}

require_calendar_version() {
  [[ "$canonical_version" =~ '^([0-9]{2})\.([1-9][0-9]?)\.([1-9][0-9]?)\.([1-9][0-9]*)$' ]] || {
    print -u2 "CFBundleVersion must be a YY.M.D.N version, got: $canonical_version"
    exit 1
  }
  release_date=$(printf '20%s-%02d-%02d' "${(@)match[1,3]}")
  # BSD date normalises an impossible date instead of rejecting it.
  [[ "$(date -j -f '%Y-%m-%d' "$release_date" '+%Y-%m-%d' 2>/dev/null)" == "$release_date" ]] || {
    print -u2 "CFBundleVersion does not carry a valid date: $canonical_version"
    exit 1
  }
}

require_matching_extension_version() {
  [[ "$display_version" == "$canonical_version" ]] || {
    print -u2 "CFBundleShortVersionString $display_version and CFBundleVersion $canonical_version disagree in Kontext-Info.plist"
    exit 1
  }
  [[ "$extension_display_version" == "$canonical_version" ]] || {
    print -u2 "FinderSync CFBundleShortVersionString $extension_display_version does not match host version $canonical_version"
    exit 1
  }
  [[ "$extension_canonical_version" == "$canonical_version" ]] || {
    print -u2 "FinderSync CFBundleVersion $extension_canonical_version does not match host version $canonical_version"
    exit 1
  }
}

extract_release_notes() {
  [[ -n "${release_date:-}" ]] || require_calendar_version
  local changelog_path="$release_repo_root/CHANGELOG.md"
  [[ -f "$changelog_path" ]] || {
    print -u2 "CHANGELOG.md is missing"
    return 1
  }
  local heading="## $canonical_version — $release_date"
  local notes
  notes=$(awk -v version="$canonical_version" -v heading="$heading" '
    BEGIN { prefix = "## " version }
    {
      lines[NR] = $0
      if (substr($0, 1, length(prefix)) == prefix &&
          (length($0) == length(prefix) || substr($0, length(prefix) + 1, 1) == " ")) {
        count++
        if (count == 1) start = NR
      }
    }
    END {
      if (count == 0) {
        printf "CHANGELOG.md has no section '\''%s'\''\n", heading > "/dev/stderr"
        exit 1
      }
      if (count > 1) {
        printf "CHANGELOG.md has duplicate sections for %s\n", version > "/dev/stderr"
        exit 1
      }
      if (lines[start] != heading) {
        printf "CHANGELOG.md has no section '\''%s'\''\n", heading > "/dev/stderr"
        exit 1
      }
      for (i = start + 1; i <= NR; i++) {
        if (lines[i] ~ /^## /) break
        print lines[i]
      }
    }
  ' "$changelog_path") || return 1
  [[ -n "${notes//[[:space:]]/}" ]] || {
    print -u2 "CHANGELOG.md section for $canonical_version is empty"
    return 1
  }
  print -r -- "$notes"
}
