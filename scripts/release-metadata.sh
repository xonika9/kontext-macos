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
dmg_name="Kontext-$canonical_version.dmg"

set_release_paths() {
  release_dir=$1
  while [[ "$release_dir" != "/" && "$release_dir" == */ ]]; do
    release_dir=${release_dir%/}
  done
  dmg_path="$release_dir/$dmg_name"
  appcast_path="$release_dir/appcast.xml"
  checksums_path="$release_dir/SHA256SUMS"
  release_notes_path="$release_dir/RELEASE_NOTES.md"
  sparkle_notes_path="$release_dir/Kontext-$canonical_version.md"
}
set_release_paths "${KONTEXT_RELEASE_DIR:-"$release_repo_root/dist/release"}"

sparkle_tools="$release_repo_root/.build/artifacts/sparkle/Sparkle/bin"
keychain_timeout_seconds=${KONTEXT_KEYCHAIN_TIMEOUT_SECONDS:-20}

secret_token_patterns=(
  '-----BEGIN [A-Z0-9 ]*PRIVATE KEY'
  '(^|[^A-Za-z0-9_-])sk-[A-Za-z0-9_-]{16,}'
  '(^|[^A-Za-z0-9_-])gh[pousr]_[A-Za-z0-9_-]{20,}'
  '(^|[^A-Za-z0-9_-])github_pat_[A-Za-z0-9_-]{20,}'
  '(^|[^A-Za-z0-9])(AKIA|ASIA)[0-9A-Z]{16}([^A-Za-z0-9]|$)'
  '(^|[^A-Za-z0-9_-])xox[baprs]-[A-Za-z0-9-]{10,}'
  '(^|[^A-Za-z0-9_-])AIza[0-9A-Za-z_-]{35}([^A-Za-z0-9_-]|$)'
)

require_command() {
  local tool=$1
  command -v "$tool" >/dev/null 2>&1 || fail "Required tool is missing: $tool"
}

require_sparkle_tools() {
  [[ -x "$sparkle_tools/generate_appcast" ]] \
    || fail "Sparkle tools are missing: generate_appcast. Run 'swift build' first."
  [[ -x "$sparkle_tools/sign_update" ]] \
    || fail "Sparkle tools are missing: sign_update. Run 'swift build' first."
}

run_with_timeout() {
  local seconds=$1
  local label=$2
  shift 2
  [[ "$seconds" =~ '^[1-9][0-9]*$' ]] || {
    print -u2 "Timeout for $label must be a positive integer number of seconds, got: $seconds"
    return 1
  }
  (( $# > 0 )) || {
    print -u2 "Timed out operation requires a command for $label"
    return 1
  }
  require_command python3
  python3 - "$seconds" "$label" "$@" <<'PY'
import os
import signal
import subprocess
import sys
import time

seconds = int(sys.argv[1])
label = sys.argv[2]
command = sys.argv[3:]

HANDLED_SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
pending_signal = None
in_wait = False
process = None


class _SignalInterrupt(BaseException):
    def __init__(self, signum):
        self.signum = signum


def handle_signal(signum, _frame):
    global pending_signal
    if pending_signal is None:
        pending_signal = signum
    if in_wait:
        raise _SignalInterrupt(signum)


def ignore_termination_signals():
    for sig in HANDLED_SIGNALS:
        signal.signal(sig, signal.SIG_IGN)


def terminate_group():
    ignore_termination_signals()
    if process is None:
        return
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except ProcessLookupError:
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            pass
        return
    except PermissionError:
        pass
    deadline = time.monotonic() + 2
    while process.poll() is None and time.monotonic() < deadline:
        time.sleep(0.05)
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
    try:
        process.wait(timeout=2)
    except subprocess.TimeoutExpired:
        pass
    kill_deadline = time.monotonic() + 1
    while time.monotonic() < kill_deadline:
        try:
            os.killpg(process.pid, 0)
        except (ProcessLookupError, PermissionError):
            break
        time.sleep(0.02)


for sig in HANDLED_SIGNALS:
    signal.signal(sig, handle_signal)

if pending_signal is not None:
    sys.exit(128 + pending_signal)

try:
    process = subprocess.Popen(command, start_new_session=True)
except OSError as error:
    print(f"Could not run {label}: {error}", file=sys.stderr)
    sys.exit(127)

if pending_signal is not None:
    terminate_group()
    sys.exit(128 + pending_signal)

try:
    try:
        in_wait = True
        if pending_signal is not None:
            raise _SignalInterrupt(pending_signal)
        status = process.wait(timeout=seconds)
    finally:
        in_wait = False
except subprocess.TimeoutExpired:
    terminate_group()
    print(
        f"Timed out waiting for {label} after {seconds}s "
        "(macOS Keychain may be waiting for interactive approval)",
        file=sys.stderr,
    )
    sys.exit(124)
except _SignalInterrupt as interrupted:
    terminate_group()
    sys.exit(128 + interrupted.signum)

if pending_signal is not None:
    terminate_group()
    sys.exit(128 + pending_signal)

if status < 0:
    sys.exit(128 + (-status))
sys.exit(status)
PY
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

is_valid_calendar_date() {
  local year=$(( 2000 + 10#$1 ))
  local month=$(( 10#$2 ))
  local day=$(( 10#$3 ))
  (( month >= 1 && month <= 12 && day >= 1 )) || return 1
  local max_day
  case $month in
    1|3|5|7|8|10|12) max_day=31 ;;
    4|6|9|11) max_day=30 ;;
    2)
      if (( (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 )); then
        max_day=29
      else
        max_day=28
      fi
      ;;
  esac
  (( day <= max_day ))
}

calendar_version_pattern='^([0-9]{2})\.([1-9][0-9]?)\.([1-9][0-9]?)\.([1-9][0-9]*)$'

is_valid_calendar_version() {
  local version=$1
  local -a match mbegin mend
  [[ "$version" =~ $calendar_version_pattern ]] || return 1
  is_valid_calendar_date "${(@)match[1,3]}"
}

calendar_version_gt() {
  local -a left right
  left=(${(s:.:)1})
  right=(${(s:.:)2})
  local i
  for i in 1 2 3 4; do
    if (( 10#${left[i]} != 10#${right[i]} )); then
      (( 10#${left[i]} > 10#${right[i]} ))
      return
    fi
  done
  return 1
}

highest_calendar_version_tag() {
  local tags
  tags=$(git -C "$release_repo_root" tag --list 2>/dev/null) || {
    print -u2 "Could not list git tags in $release_repo_root"
    return 1
  }
  local highest_version=""
  local tag version
  for tag in ${(f)tags}; do
    [[ "$tag" == v* ]] || continue
    version=${tag#v}
    is_valid_calendar_version "$version" || continue
    if [[ -z "$highest_version" ]] || calendar_version_gt "$version" "$highest_version"; then
      highest_version=$version
    fi
  done
  [[ -n "$highest_version" ]] && print -r -- "v$highest_version"
  return 0
}

require_calendar_version() {
  local -a match mbegin mend
  [[ "$canonical_version" =~ $calendar_version_pattern ]] \
    || fail "CFBundleVersion must be a YY.M.D.N version, got: $canonical_version"
  is_valid_calendar_date "${(@)match[1,3]}" \
    || fail "CFBundleVersion does not carry a valid date: $canonical_version"
  release_date=$(printf '20%s-%02d-%02d' "${(@)match[1,3]}")
}

require_strictly_increasing_version() {
  local version=${1:-$canonical_version}
  is_valid_calendar_version "$version" || {
    print -u2 "Version must be a valid YY.M.D.N calendar version, got: $version"
    return 1
  }
  local target_tag="v$version"
  local tag_check_status=0
  git -C "$release_repo_root" show-ref --verify --quiet "refs/tags/$target_tag" 2>/dev/null || tag_check_status=$?
  if (( tag_check_status == 0 )); then
    print -u2 "Release tag $target_tag already exists; bump to a strictly newer version"
    return 1
  elif (( tag_check_status != 1 )); then
    print -u2 "Could not inspect git tags in $release_repo_root"
    return 1
  fi

  local highest_tag
  highest_tag=$(highest_calendar_version_tag) || return 1
  if [[ -n "$highest_tag" ]]; then
    local highest_version=${highest_tag#v}
    if ! calendar_version_gt "$version" "$highest_version"; then
      print -u2 "Version $version must be strictly greater than existing release tag $highest_tag"
      return 1
    fi
  fi
}

require_matching_extension_version() {
  [[ "$display_version" == "$canonical_version" ]] \
    || fail "CFBundleShortVersionString $display_version and CFBundleVersion $canonical_version disagree in Kontext-Info.plist"
  [[ "$extension_display_version" == "$canonical_version" ]] \
    || fail "FinderSync CFBundleShortVersionString $extension_display_version does not match host version $canonical_version"
  [[ "$extension_canonical_version" == "$canonical_version" ]] \
    || fail "FinderSync CFBundleVersion $extension_canonical_version does not match host version $canonical_version"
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
    function try_open_fence(s,    i, n, spaces, ch, run, rest) {
      n = length(s)
      i = 1
      spaces = 0
      while (i <= n && substr(s, i, 1) == " ") {
        spaces++
        i++
      }
      if (spaces > 3 || i > n) return 0
      ch = substr(s, i, 1)
      if (ch != "`" && ch != "~") return 0
      run = 0
      while (i <= n && substr(s, i, 1) == ch) {
        run++
        i++
      }
      if (run < 3) return 0
      rest = substr(s, i)
      if (ch == "`" && index(rest, "`") > 0) return 0
      fence_char = ch
      fence_len = run
      return 1
    }
    function is_closing_fence(s, ch, min_len,    i, n, spaces, run, c) {
      n = length(s)
      i = 1
      spaces = 0
      while (i <= n && substr(s, i, 1) == " ") {
        spaces++
        i++
      }
      if (spaces > 3) return 0
      run = 0
      while (i <= n && substr(s, i, 1) == ch) {
        run++
        i++
      }
      if (run < min_len) return 0
      while (i <= n) {
        c = substr(s, i, 1)
        if (c != " " && c != "\t") return 0
        i++
      }
      return 1
    }
    function html_comment_block_start(s,    i, n, spaces) {
      n = length(s)
      i = 1
      spaces = 0
      while (i <= n && substr(s, i, 1) == " ") {
        spaces++
        i++
      }
      if (spaces > 3) return 0
      if (substr(s, i, 4) == "<!--") return i
      return 0
    }
    function strip_inline_comments(line,    visible, open_idx, rest, close_idx) {
      visible = ""
      while (length(line) > 0) {
        open_idx = index(line, "<!--")
        if (open_idx == 0) {
          visible = visible line
          break
        }
        rest = substr(line, open_idx + 4)
        close_idx = index(rest, "-->")
        if (close_idx == 0) {
          visible = visible line
          break
        }
        visible = visible substr(line, 1, open_idx - 1)
        line = substr(rest, close_idx + 3)
      }
      return visible
    }
    function is_visible_substantive(visible) {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", visible)
      return (visible != "" && visible !~ /^###+([[:space:]]|$)/)
    }
    BEGIN {
      prefix = "## " version
      in_fence = 0
      fence_char = ""
      fence_len = 0
      in_block_comment = 0
    }
    {
      lines[NR] = $0
      is_h2[NR] = 0
      is_substantive[NR] = 0
      if (in_fence) {
        is_substantive[NR] = 1
        if (is_closing_fence($0, fence_char, fence_len)) {
          in_fence = 0
          fence_char = ""
          fence_len = 0
        }
      } else if (in_block_comment) {
        close_idx = index($0, "-->")
        if (close_idx > 0) {
          in_block_comment = 0
          visible = strip_inline_comments(substr($0, close_idx + 3))
          if (is_visible_substantive(visible)) {
            is_substantive[NR] = 1
          }
        }
      } else if (try_open_fence($0)) {
        in_fence = 1
        is_substantive[NR] = 1
      } else if ((comment_start = html_comment_block_start($0)) > 0) {
        close_idx = index(substr($0, comment_start + 2), "-->")
        if (close_idx == 0) {
          in_block_comment = 1
        } else {
          visible = strip_inline_comments(substr($0, comment_start + 2 + close_idx + 2))
          if (is_visible_substantive(visible)) {
            is_substantive[NR] = 1
          }
        }
      } else {
        if ($0 ~ /^## /) {
          is_h2[NR] = 1
          if (substr($0, 1, length(prefix)) == prefix &&
              (length($0) == length(prefix) || substr($0, length(prefix) + 1, 1) == " ")) {
            count++
            if (count == 1) start = NR
          }
        }
        visible = strip_inline_comments($0)
        if (is_visible_substantive(visible)) {
          is_substantive[NR] = 1
        }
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
      has_content = 0
      for (i = start + 1; i <= NR; i++) {
        if (is_h2[i]) break
        print lines[i]
        if (is_substantive[i]) {
          has_content = 1
        }
      }
      if (!has_content) {
        printf "CHANGELOG.md section for %s is empty\n", version > "/dev/stderr"
        exit 1
      }
    }
  ' "$changelog_path") || return 1
  print -r -- "$notes"
}
