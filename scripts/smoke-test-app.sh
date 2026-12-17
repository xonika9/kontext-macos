#!/bin/zsh

set -euo pipefail
zmodload zsh/system

repo_root=${0:A:h:h}
# Sourced before the argument is read: the shared facts also define app_path,
# and here the path under test comes first.
source "${0:A:h}/release-metadata.sh"
app_path=${1:-"$repo_root/dist/Kontext.app"}
app_path=${app_path:A}
info_plist="$app_path/Contents/Info.plist"
executable="$app_path/Contents/MacOS/Kontext"
resources_dir="$app_path/Contents/Resources"
icon="$resources_dir/Kontext.icns"
appex_path="$app_path/Contents/PlugIns/KontextFinderSync.appex"
appex_info_plist="$appex_path/Contents/Info.plist"
appex_executable="$appex_path/Contents/MacOS/KontextFinderSync"
appex_resources_dir="$appex_path/Contents/Resources"
plist_buddy=/usr/libexec/PlistBuddy
smoke_pids=()
typeset -A smoke_start_tokens
entitlements_file=
smoke_temp_root=
registered_app=
registered_appex=
lsregister_tool=$(command -v lsregister 2>/dev/null || true)
if [[ -z "$lsregister_tool" ]]; then
  lsregister_tool="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
fi

fail() {
  print -u2 "$1"
  exit 1
}

read_plist_value() {
  plutil -extract "$2" raw -expect "$3" -o - "$1"
}

require_plist_string() {
  local plist=$1 key=$2 expected=$3 message=$4 actual
  actual=$("$plist_buddy" -c "Print :$key" "$plist" 2>/dev/null) || fail "$message"
  [[ "$actual" == "$expected" ]] || fail "$message: expected '$expected', got '$actual'"
}

# Ownership comes from the launch itself: the pid is this shell's child and the
# kernel start time protects against a recycled pid during cleanup.
process_start_token() {
  local pid=$1 token
  token=$(ps -p "$pid" -o lstart= 2>/dev/null) || return 1
  token=${token#"${token%%[![:space:]]*}"}
  token=${token%"${token##*[![:space:]]}"}
  [[ -n "$token" ]] || return 1
  print -r -- "$token"
}

process_state() {
  local pid=$1 state
  state=$(ps -p "$pid" -o stat= 2>/dev/null) || return 1
  state=${state#"${state%%[![:space:]]*}"}
  state=${state%"${state##*[![:space:]]}"}
  [[ -n "$state" ]] || return 1
  print -r -- "$state"
}

process_is_present() {
  local pid=$1
  [[ "$pid" == <-> ]] || return 1
  kill -0 "$pid" 2>/dev/null
}

# Prints owned, gone or unclear. Only an owned process may receive a signal.
process_classification() {
  local pid=$1 expected=${smoke_start_tokens[$1]:-} state current
  [[ "$pid" == <-> ]] || {
    print unclear
    return
  }
  state=$(process_state "$pid") || {
    print gone
    return
  }
  [[ "$state" == Z* ]] && {
    print gone
    return
  }
  [[ -n "$expected" ]] || {
    print unclear
    return
  }
  current=$(process_start_token "$pid") || {
    print unclear
    return
  }
  if [[ "$current" == "$expected" ]]; then
    print owned
  else
    print unclear
  fi
}

require_owned_running() {
  local pid=$1 message=$2
  case "$(process_classification "$pid")" in
    owned)
      return 0
      ;;
    gone)
      print -u2 "$message"
      return 1
      ;;
    *)
      print -u2 "Cannot verify ownership of launched process $pid; refusing to signal or continue"
      return 1
      ;;
  esac
}

launched_pid=
launch_instance() {
  local pid token
  env KONTEXT_SMOKE_SKIP_REGISTRATION=1 "$executable" >/dev/null 2>&1 &
  pid=$!
  [[ "$pid" == <-> && "$pid" != 0 ]] || {
    print -u2 "Could not start application: $app_path"
    exit 1
  }
  smoke_pids+=("$pid")
  if token=$(process_start_token "$pid"); then
    smoke_start_tokens[$pid]="$token"
  fi
  launched_pid=$pid
}

session_is_busy() {
  [[ -e "$instance_lock" ]] || return 1
  local lock_fd
  if zsystem flock -t 0 -f lock_fd "$instance_lock" 2>/dev/null; then
    zsystem flock -u "$lock_fd" 2>/dev/null || true
    return 1
  fi
  return 0
}

cleanup_smoke_processes() {
  local pid deadline
  if (( ${#smoke_pids[@]} == 0 )); then
    return 0
  fi

  for pid in "${smoke_pids[@]}"; do
    case "$(process_classification "$pid")" in
      owned)
        kill -TERM "$pid" 2>/dev/null || true
        ;;
      unclear)
        if process_is_present "$pid"; then
          print -u2 "Refusing to signal process $pid: ownership is unclear"
        fi
        ;;
    esac
  done

  deadline=$((SECONDS + 5))
  while (( SECONDS < deadline )); do
    local -i alive=0
    for pid in "${smoke_pids[@]}"; do
      if [[ "$(process_classification "$pid")" == owned ]]; then
        alive=1
      fi
    done
    if (( alive == 0 )); then
      return 0
    fi
    sleep 0.1
  done

  for pid in "${smoke_pids[@]}"; do
    if [[ "$(process_classification "$pid")" == owned ]]; then
      kill -KILL "$pid" 2>/dev/null || true
    fi
  done
  return 0
}

cleanup() {
  cleanup_smoke_processes || true
  if [[ -n "$registered_app" ]]; then
    "$lsregister_tool" -u "$app_path" >/dev/null 2>&1 || true
  fi
  if [[ -n "$registered_appex" ]]; then
    pluginkit -r "$appex_path" >/dev/null 2>&1 || true
  fi
  if [[ -n "$smoke_temp_root" ]]; then
    rm -rf "$smoke_temp_root"
  fi
  if [[ -n "$entitlements_file" ]]; then
    rm -f "$entitlements_file"
  fi
}

compare_resources() {
  local directory=$1 label=$2
  shift 2
  local -a expected=("$@") actual=()
  [[ -d "$directory" ]] || fail "${label} resources directory is missing: $directory"
  while IFS= read -r -d '' entry; do
    actual+=("${entry:t}")
  done < <(find "$directory" -mindepth 1 -maxdepth 1 -print0)
  expected=(${(o)expected})
  actual=(${(o)actual})
  local expected_list=${(j:, :)expected}
  local actual_list=${(j:, :)actual}
  [[ "${(j:,:)actual}" == "${(j:,:)expected}" ]] \
    || fail "${label} Contents/Resources must contain exactly [${expected_list}]; found [${actual_list}]"
}

encode_url_component() {
  python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

dispatch_kontext_url() {
  local url=$1
  open -g "$url" >/dev/null 2>&1 || {
    print -u2 "Could not dispatch a kontext URL through LaunchServices"
    return 1
  }
}

wait_for_file() {
  local file_path=$1 deadline=$((SECONDS + 5))
  while (( SECONDS < deadline )); do
    if [[ -f "$file_path" ]]; then
      return 0
    fi
    sleep 0.1
  done
  [[ -f "$file_path" ]]
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

[[ -d "$app_path" ]] || {
  print -u2 "Application bundle is missing: $app_path"
  exit 1
}
[[ -x "$executable" ]] || {
  print -u2 "Application executable is not executable: $executable"
  exit 1
}
[[ -f "$appex_info_plist" ]] || fail "FinderSync Info.plist is missing: $appex_info_plist"
[[ -x "$appex_executable" ]] || fail "FinderSync executable is not executable: $appex_executable"

plutil -lint "$info_plist"
plutil -lint "$appex_info_plist"

bundle_identifier=$("$plist_buddy" -c "Print :CFBundleIdentifier" "$info_plist")
[[ "$bundle_identifier" == "dev.gotacat.Kontext" ]] \
  || fail "Unexpected host CFBundleIdentifier: $bundle_identifier"
require_plist_string "$info_plist" "CFBundleDisplayName" "Kontext" "Unexpected host CFBundleDisplayName"
require_plist_string "$info_plist" "LSUIElement" "true" "Host Info.plist must set LSUIElement=true"
require_plist_string "$info_plist" "LSMinimumSystemVersion" "26.0" "Host Info.plist LSMinimumSystemVersion must be 26.0"
require_plist_string "$info_plist" "CFBundleIconFile" "Kontext.icns" "Host Info.plist must set CFBundleIconFile=Kontext.icns"

python3 - "$info_plist" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "rb") as handle:
    info = plistlib.load(handle)

url_types = info.get("CFBundleURLTypes")
schemes = []
if isinstance(url_types, list):
    for entry in url_types:
        if isinstance(entry, dict) and isinstance(entry.get("CFBundleURLSchemes"), list):
            schemes.extend(entry["CFBundleURLSchemes"])
if "kontext" not in schemes:
    print("Host Info.plist CFBundleURLTypes must declare the kontext URL scheme", file=sys.stderr)
    sys.exit(1)
PY

packaged_feed_url=$(read_plist_value "$info_plist" SUFeedURL string) \
  || fail "Packaged Info.plist is missing string SUFeedURL"
[[ "$packaged_feed_url" == https://* ]] \
  || fail "SUFeedURL must be served over HTTPS: $packaged_feed_url"
[[ "$packaged_feed_url" == "$feed_url" ]] \
  || fail "SUFeedURL does not match Kontext-Info.plist: $packaged_feed_url"

packaged_public_key=$(read_plist_value "$info_plist" SUPublicEDKey string) \
  || fail "Packaged Info.plist is missing string SUPublicEDKey"
[[ "$packaged_public_key" =~ '^[A-Za-z0-9+/]{43}=$' ]] \
  || fail "SUPublicEDKey must be a 32-byte base64 Ed25519 public key"
key_byte_count=$(print -rn -- "$packaged_public_key" | base64 -D 2>/dev/null | wc -c) \
  || fail "SUPublicEDKey is not valid base64"
key_byte_count=${key_byte_count//[[:space:]]/}
[[ "$key_byte_count" == "32" ]] \
  || fail "SUPublicEDKey must decode to exactly 32 bytes, got $key_byte_count"
[[ "$packaged_public_key" == "$public_ed_key" ]] \
  || fail "SUPublicEDKey does not match Kontext-Info.plist"

source_auto_checks=$(read_plist_value "$info_plist_path" SUEnableAutomaticChecks bool) \
  || fail "Source Info.plist is missing boolean SUEnableAutomaticChecks"
[[ "$source_auto_checks" == "true" ]] \
  || fail "Source Info.plist must enable SUEnableAutomaticChecks"
packaged_auto_checks=$(read_plist_value "$info_plist" SUEnableAutomaticChecks bool) \
  || fail "Packaged Info.plist is missing boolean SUEnableAutomaticChecks"
[[ "$packaged_auto_checks" == "true" ]] \
  || fail "SUEnableAutomaticChecks must be true so automatic update checks stay enabled"
[[ "$packaged_auto_checks" == "$source_auto_checks" ]] \
  || fail "SUEnableAutomaticChecks does not match Kontext-Info.plist"

source_auto_update=$(read_plist_value "$info_plist_path" SUAutomaticallyUpdate bool) \
  || fail "Source Info.plist is missing boolean SUAutomaticallyUpdate"
[[ "$source_auto_update" == "false" ]] \
  || fail "Source Info.plist must disable SUAutomaticallyUpdate so the user confirms installation"
packaged_auto_update=$(read_plist_value "$info_plist" SUAutomaticallyUpdate bool) \
  || fail "Packaged Info.plist is missing boolean SUAutomaticallyUpdate"
[[ "$packaged_auto_update" == "false" ]] \
  || fail "SUAutomaticallyUpdate must be false so the user confirms installation"
[[ "$packaged_auto_update" == "$source_auto_update" ]] \
  || fail "SUAutomaticallyUpdate does not match Kontext-Info.plist"

source_check_interval=$(read_plist_value "$info_plist_path" SUScheduledCheckInterval integer) \
  || fail "Source Info.plist is missing integer SUScheduledCheckInterval"
[[ "$source_check_interval" =~ '^[0-9]+$' && "$source_check_interval" -gt 0 ]] \
  || fail "Source Info.plist SUScheduledCheckInterval must be a positive integer: $source_check_interval"
packaged_check_interval=$(read_plist_value "$info_plist" SUScheduledCheckInterval integer) \
  || fail "Packaged Info.plist is missing integer SUScheduledCheckInterval"
[[ "$packaged_check_interval" =~ '^[0-9]+$' ]] \
  || fail "SUScheduledCheckInterval must be a positive integer: $packaged_check_interval"
(( packaged_check_interval > 0 )) \
  || fail "SUScheduledCheckInterval must be a positive integer: $packaged_check_interval"
[[ "$packaged_check_interval" == "$source_check_interval" ]] \
  || fail "SUScheduledCheckInterval does not match Kontext-Info.plist: $packaged_check_interval"

host_short_version=$("$plist_buddy" -c "Print :CFBundleShortVersionString" "$info_plist")
host_build_version=$("$plist_buddy" -c "Print :CFBundleVersion" "$info_plist")
[[ "$host_short_version" == "$display_version" ]] \
  || fail "Host CFBundleShortVersionString does not match Kontext-Info.plist: $host_short_version"
[[ "$host_build_version" == "$canonical_version" ]] \
  || fail "Host CFBundleVersion does not match Kontext-Info.plist: $host_build_version"

appex_bundle_identifier=$("$plist_buddy" -c "Print :CFBundleIdentifier" "$appex_info_plist")
[[ "$appex_bundle_identifier" == "dev.gotacat.Kontext.FinderSync" ]] \
  || fail "Unexpected FinderSync CFBundleIdentifier: $appex_bundle_identifier"
require_plist_string "$appex_info_plist" "CFBundlePackageType" "XPC!" \
  "FinderSync Info.plist must set CFBundlePackageType to XPC!"
require_plist_string "$appex_info_plist" "NSExtension:NSExtensionPointIdentifier" "com.apple.FinderSync" \
  "FinderSync Info.plist must set NSExtensionPointIdentifier to com.apple.FinderSync"
require_plist_string "$appex_info_plist" "NSExtension:NSExtensionPrincipalClass" "KontextFinderSync" \
  "FinderSync Info.plist must set NSExtensionPrincipalClass to KontextFinderSync"
require_plist_string "$appex_info_plist" "LSMinimumSystemVersion" "26.0" \
  "FinderSync Info.plist LSMinimumSystemVersion must be 26.0"

appex_short_version=$("$plist_buddy" -c "Print :CFBundleShortVersionString" "$appex_info_plist")
appex_build_version=$("$plist_buddy" -c "Print :CFBundleVersion" "$appex_info_plist")
[[ "$appex_short_version" == "$host_short_version" ]] \
  || fail "FinderSync CFBundleShortVersionString $appex_short_version does not match host $host_short_version"
[[ "$appex_build_version" == "$host_build_version" ]] \
  || fail "FinderSync CFBundleVersion $appex_build_version does not match host $host_build_version"

compare_resources "$resources_dir" "Host" Kontext.icns ru.lproj en.lproj
compare_resources "$appex_resources_dir" "FinderSync" ru.lproj en.lproj
for language in ru en; do
  [[ -s "$resources_dir/$language.lproj/Localizable.strings" ]] \
    || fail "Host $language.lproj/Localizable.strings is missing or empty"
  [[ -s "$appex_resources_dir/$language.lproj/Localizable.strings" ]] \
    || fail "FinderSync $language.lproj/Localizable.strings is missing or empty"
done
[[ -s "$icon" ]] || fail "Application icon is missing or empty: $icon"

sparkle_framework="$app_path/Contents/Frameworks/Sparkle.framework"
[[ -d "$sparkle_framework" ]] \
  || fail "Sparkle.framework is missing from the bundle: $sparkle_framework"

# The shipped bundle must not contain private maintainer tooling, develop-time
# Sparkle headers or SwiftPM resource bundles.
while IFS= read -r -d '' entry; do
  [[ "$entry" == "$app_path" ]] && continue
  relative=${entry#"$app_path"/}
  for component in "${(s:/:)relative}"; do
    case "$component" in
      .claude|.agents|.git|SKILL.md|AGENTS.md|CLAUDE.md)
        fail "Bundle contains private file: $relative" ;;
    esac
  done
  case "/$relative/" in
    */Headers/*|*/PrivateHeaders/*|*/Modules/*)
      fail "Bundle contains Sparkle header material: $relative" ;;
  esac
  case "$relative" in
    *.h|*.modulemap|*.swiftmodule|*.swiftinterface)
      fail "Bundle contains Sparkle header material: $relative" ;;
  esac
done < <(find "$app_path" -print0)

while IFS= read -r -d '' bundle_entry; do
  fail "Bundle contains SwiftPM resource bundle: ${bundle_entry#"$app_path"/}"
done < <(find "$app_path" -type d -name '*.bundle' -print0)

# Framework symlinks must remain relative links to entries inside the bundle.
canonical_app_path=$(cd -P "$app_path" && pwd -P)
while IFS= read -r -d '' link; do
  relative=${link#"$app_path"/}
  target=$(readlink "$link")
  [[ "$target" != /* ]] \
    || fail "Bundle symlink must be relative: $relative -> $target"
  [[ -e "$link" ]] \
    || fail "Bundle symlink is broken: $relative -> $target"
  resolved=${link:A}
  [[ "$resolved" == "${canonical_app_path%/}"/* ]] \
    || fail "Bundle symlink escapes the bundle: $relative -> $target"
done < <(find "$app_path" -type l -print0)

# The application is Apple Silicon only; every Mach-O binary in the bundle,
# including nested helpers and the Finder extension, must carry only arm64.
executable_architectures=$(lipo -archs "$executable" 2>/dev/null) \
  || fail "Application executable is not a Mach-O binary: $executable"
[[ "$executable_architectures" == "arm64" ]] \
  || fail "Application executable must be arm64 only, got: $executable_architectures"
appex_architectures=$(lipo -archs "$appex_executable" 2>/dev/null) \
  || fail "FinderSync executable is not a Mach-O binary: $appex_executable"
[[ "$appex_architectures" == "arm64" ]] \
  || fail "FinderSync executable must be arm64 only, got: $appex_architectures"
while IFS= read -r -d '' binary; do
  architectures=$(lipo -archs "$binary" 2>/dev/null) || continue
  [[ -n "$architectures" ]] || continue
  [[ "$architectures" == "arm64" ]] \
    || fail "Bundle binary must be arm64 only: ${binary#"$app_path"/} ($architectures)"
done < <(find "$app_path" -type f -print0)

nm -u "$appex_executable" 2>/dev/null | grep -q '_NSExtensionMain' \
  || fail "FinderSync executable does not import _NSExtensionMain: $appex_executable"

# The extension must keep its sandbox and the read-only exception for the
# shared support directory after packaging and signing.
entitlements_file=$(mktemp "${TMPDIR:-/tmp}/kontext-entitlements.XXXXXX")
codesign -d --entitlements :- "$appex_path" > "$entitlements_file" 2>/dev/null \
  || fail "Could not read entitlements from FinderSync extension: $appex_path"
[[ -s "$entitlements_file" ]] \
  || fail "FinderSync extension carries no entitlements: $appex_path"
python3 - "$entitlements_file" <<'PY'
import plistlib
import sys

try:
    with open(sys.argv[1], "rb") as handle:
        entitlements = plistlib.load(handle)
except Exception as error:
    print(f"FinderSync extension entitlements are not a valid plist: {error}", file=sys.stderr)
    sys.exit(1)

if entitlements.get("com.apple.security.app-sandbox") is not True:
    print("FinderSync extension must enable com.apple.security.app-sandbox", file=sys.stderr)
    sys.exit(1)

exception_key = "com.apple.security.temporary-exception.files.home-relative-path.read-only"
required_path = "/Library/Application Support/Kontext/"
allowed_paths = entitlements.get(exception_key)
if not isinstance(allowed_paths, list) or required_path not in allowed_paths:
    print(
        "FinderSync extension entitlements must include "
        f"{exception_key} for {required_path}",
        file=sys.stderr,
    )
    sys.exit(1)
PY

codesign --verify --deep --strict --verbose=2 "$app_path" \
  || fail "Code signature verification failed: $app_path"

if [[ "${KONTEXT_SMOKE_STATIC_ONLY:-0}" == "1" ]]; then
  print "Static checks passed: $app_path"
  exit 0
fi

instance_lock="$HOME/Library/Application Support/Kontext/$bundle_identifier.instance.lock"
if session_is_busy; then
  print -u2 "Another copy of Kontext already owns this user session (bundle $bundle_identifier)."
  print -u2 "Session lock is held: $instance_lock"
  print -u2 "Quit the running copy before running the smoke test."
  exit 1
fi

launch_instance
primary_pid=$launched_pid
sleep 1
if ! require_owned_running "$primary_pid" "Application exited during smoke test: $app_path"; then
  exit 1
fi
if ! session_is_busy; then
  print -u2 "Application did not claim the user session lock: $instance_lock"
  exit 1
fi

# A second copy must hand the session back to the running one and exit before
# it can add another menu bar icon.
launch_instance
second_pid=$launched_pid
deadline=$((SECONDS + 5))
while true; do
  case "$(process_classification "$second_pid")" in
    owned)
      if (( SECONDS >= deadline )); then
        print -u2 "Second instance did not exit within 5 seconds: $second_pid"
        exit 1
      fi
      sleep 0.1
      ;;
    gone)
      break
      ;;
    *)
      print -u2 "Cannot verify ownership of launched process $second_pid; refusing to signal or continue"
      exit 1
      ;;
  esac
done

if wait "$second_pid"; then
  second_status=0
else
  second_status=$?
fi
if (( second_status != 0 )); then
  print -u2 "Second instance exited with status $second_status: $app_path"
  exit 1
fi
if ! require_owned_running "$primary_pid" "The original instance exited during smoke test: $app_path"; then
  exit 1
fi

token_file="$HOME/Library/Application Support/Kontext/ipc.token"
token=
deadline=$((SECONDS + 5))
while (( SECONDS < deadline )); do
  if [[ -r "$token_file" ]]; then
    candidate=$(<"$token_file")
    candidate=${candidate//[[:space:]]/}
    if [[ "$candidate" =~ '^[0-9a-fA-F]{64}$' ]]; then
      token=$candidate
      break
    fi
  fi
  sleep 0.1
done
[[ -n "$token" ]] || {
  print -u2 "Application did not create a valid IPC token: $token_file"
  exit 1
}

smoke_temp_root=$(mktemp -d "${TMPDIR:-/tmp}/kontext-smoke.XXXXXX")
create_dir="$smoke_temp_root/create"
reject_dir="$smoke_temp_root/reject"
mkdir -p "$create_dir" "$reject_dir"

registered_app=1
"$lsregister_tool" -f "$app_path" >/dev/null 2>&1 \
  || fail "Could not register application with LaunchServices: $app_path"

create_url="kontext://run?action=createFile&target=$(encode_url_component "$create_dir")&template=md&token=$token"
dispatch_kontext_url "$create_url" || exit 1
if ! wait_for_file "$create_dir/Untitled.md"; then
  fail "Authenticated kontext://run createFile did not create Untitled.md in $create_dir"
fi

dispatch_kontext_url "$create_url" || exit 1
if ! wait_for_file "$create_dir/Untitled 2.md"; then
  fail "Authenticated kontext://run createFile did not create Untitled 2.md in $create_dir"
fi

bad_token=$(printf '0%.0s' {1..64})
reject_url="kontext://run?action=createFile&target=$(encode_url_component "$reject_dir")&template=md&token=$bad_token"
dispatch_kontext_url "$reject_url" || exit 1
sleep 1
if [[ -n "$(find "$reject_dir" -mindepth 1 -print -quit)" ]]; then
  fail "kontext://run with an invalid token created a file in $reject_dir"
fi

registered_appex=1
pluginkit -a "$appex_path" >/dev/null 2>&1 \
  || fail "Could not register Finder extension with pluginkit: $appex_path"
plugin_listing=$(pluginkit -m -v -D -i "$appex_bundle_identifier" 2>/dev/null) \
  || fail "Could not query pluginkit for $appex_bundle_identifier"
print -r -- "$plugin_listing" | grep -F -- "$appex_path" >/dev/null \
  || fail "pluginkit does not list the staged Finder extension: $appex_path"

# Explicitly remove the staged registrations and confirm PlugInKit no longer
# lists this copy before declaring success, so a stale entry cannot survive.
pluginkit -r "$appex_path" >/dev/null 2>&1 || true
"$lsregister_tool" -u "$app_path" >/dev/null 2>&1 || true

deadline=$((SECONDS + 5))
while true; do
  plugin_listing=$(pluginkit -m -v -D -i "$appex_bundle_identifier" 2>/dev/null) \
    || fail "Could not query pluginkit for $appex_bundle_identifier"
  if ! print -r -- "$plugin_listing" | grep -F -- "$appex_path" >/dev/null; then
    break
  fi
  if (( SECONDS >= deadline )); then
    fail "Stale Finder extension registration remains in pluginkit: $appex_path"
  fi
  sleep 0.1
done
registered_appex=
registered_app=

print "Smoke test passed: $app_path"
