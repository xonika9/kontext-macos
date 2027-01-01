#!/bin/zsh

set -euo pipefail
zmodload zsh/system

source "${0:A:h}/release-metadata.sh"
target_app_path=${1:-"$app_path"}
target_app_path=${target_app_path:A}
info_plist="$target_app_path/Contents/Info.plist"
executable="$target_app_path/Contents/MacOS/Kontext"
resources_dir="$target_app_path/Contents/Resources"
icon="$resources_dir/Kontext.icns"
appex_path="$target_app_path/Contents/PlugIns/KontextFinderSync.appex"
appex_info_plist="$appex_path/Contents/Info.plist"
appex_executable="$appex_path/Contents/MacOS/KontextFinderSync"
appex_resources_dir="$appex_path/Contents/Resources"
smoke_pids=()
typeset -A smoke_start_tokens
smoke_temp_root=
smoke_data_dir=
url_dispatcher_bin=
registered_app=
registered_appex=
lsregister_tool=$(command -v lsregister 2>/dev/null || true)
if [[ -z "$lsregister_tool" ]]; then
  lsregister_tool="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
fi

process_field() {
  local pid=$1 column=$2 value
  value=$(ps -p "$pid" -o "$column=" 2>/dev/null) || return 1
  value=${value#"${value%%[![:space:]]*}"}
  value=${value%"${value##*[![:space:]]}"}
  [[ -n "$value" ]] || return 1
  print -r -- "$value"
}

process_start_token() {
  process_field "$1" lstart
}

process_is_present() {
  local pid=$1
  [[ "$pid" == <-> ]] || return 1
  kill -0 "$pid" 2>/dev/null
}

process_classification() {
  local pid=$1 expected=${smoke_start_tokens[$1]:-} snapshot state current
  [[ "$pid" == <-> ]] || {
    print unclear
    return
  }
  # One ps call, so the process cannot exit between reading stat and lstart.
  snapshot=$(ps -p "$pid" -o stat= -o lstart= 2>/dev/null) || snapshot=
  read -r state current <<< "$snapshot" || true
  if [[ -z "$state" ]]; then
    if process_is_present "$pid"; then
      print unclear
    else
      print gone
    fi
    return
  fi
  [[ "$state" == Z* ]] && {
    print gone
    return
  }
  if [[ -n "$expected" && "$current" == "$expected" ]]; then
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
  env KONTEXT_SMOKE_SKIP_REGISTRATION=1 KONTEXT_DATA_DIR="$smoke_data_dir" "$executable" >/dev/null 2>&1 &
  pid=$!
  [[ "$pid" == <-> && "$pid" != 0 ]] || fail "Could not start application: $target_app_path"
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

session_lock_held() {
  local expected_pid=${1:-}
  python3 - "$instance_lock" "$expected_pid" <<'PY'
import ctypes
import fcntl
import os
import stat
import struct
import sys

path = sys.argv[1]
expected_pid_raw = sys.argv[2] if len(sys.argv) > 2 else ""
flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
if hasattr(os, "O_CLOEXEC"):
    flags |= os.O_CLOEXEC

try:
    fd = os.open(path, flags)
except OSError:
    sys.exit(1)

try:
    st = os.fstat(fd)
    if not stat.S_ISREG(st.st_mode):
        sys.exit(1)
    probe = struct.pack("qqihh", 0, 0, 0, fcntl.F_WRLCK, os.SEEK_SET)
    result = fcntl.fcntl(fd, fcntl.F_GETLK, probe)
    _, _, _, lock_type, _ = struct.unpack("qqihh", result)
    if lock_type == fcntl.F_UNLCK:
        sys.exit(1)
    if not expected_pid_raw:
        sys.exit(0)
    try:
        expected_pid = int(expected_pid_raw)
    except ValueError:
        sys.exit(1)

    # BSD flock(2) reports l_pid == -1 via F_GETLK on macOS; verify that
    # expected_pid itself holds an open vnode descriptor to this exact inode
    # with XNU's FHASLOCK (0x4000) fileglob flag set.
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
    libproc.proc_pidinfo.argtypes = [
        ctypes.c_int, ctypes.c_int, ctypes.c_uint64, ctypes.c_void_p, ctypes.c_int
    ]
    libproc.proc_pidinfo.restype = ctypes.c_int
    libproc.proc_pidfdinfo.argtypes = [
        ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_void_p, ctypes.c_int
    ]
    libproc.proc_pidfdinfo.restype = ctypes.c_int

    PROC_PIDLISTFDS = 1
    PROC_PIDFDVNODEINFO = 1
    PROX_FDTYPE_VNODE = 1
    VNODE_FDINFO_SIZE = 176
    FHASLOCK = 0x4000

    class ProcFDInfo(ctypes.Structure):
        _fields_ = [("proc_fd", ctypes.c_int32), ("proc_fdtype", ctypes.c_uint32)]

    target_dev = st.st_dev & 0xFFFFFFFF
    target_ino = st.st_ino

    fd_entry_size = ctypes.sizeof(ProcFDInfo)
    fds = None
    got = 0
    for _ in range(2):
        buf_size = libproc.proc_pidinfo(expected_pid, PROC_PIDLISTFDS, 0, None, 0)
        if buf_size <= 0:
            sys.exit(1)
        count = (buf_size // fd_entry_size) + 16
        fds = (ProcFDInfo * count)()
        got = libproc.proc_pidinfo(
            expected_pid, PROC_PIDLISTFDS, 0, fds, ctypes.sizeof(fds)
        )
        if got <= 0:
            sys.exit(1)
        if got < ctypes.sizeof(fds):
            break

    vnode_buf = ctypes.create_string_buffer(VNODE_FDINFO_SIZE)
    for index in range(got // fd_entry_size):
        if fds[index].proc_fdtype != PROX_FDTYPE_VNODE:
            continue
        size = libproc.proc_pidfdinfo(
            expected_pid,
            fds[index].proc_fd,
            PROC_PIDFDVNODEINFO,
            vnode_buf,
            VNODE_FDINFO_SIZE,
        )
        if size < 40:
            continue
        fi_openflags = struct.unpack_from("I", vnode_buf.raw, 0)[0]
        vst_dev, _, _, vst_ino = struct.unpack_from("IHHQ", vnode_buf.raw, 24)
        if vst_dev == target_dev and vst_ino == target_ino and (fi_openflags & FHASLOCK):
            sys.exit(0)

    sys.exit(1)
finally:
    os.close(fd)
PY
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
    "$lsregister_tool" -u "$target_app_path" >/dev/null 2>&1 || true
  fi
  if [[ -n "$registered_appex" ]]; then
    pluginkit -r "$appex_path" >/dev/null 2>&1 || true
  fi
  if [[ -n "$smoke_temp_root" ]]; then
    rm -rf "$smoke_temp_root"
  fi
}

assert_directory_entries() {
  local directory=$1 label=$2
  shift 2
  local -a expected=("$@") actual=()
  local entry
  [[ -d "$directory" ]] || fail "${label} directory is missing: $directory"
  while IFS= read -r -d '' entry; do
    actual+=("${entry:t}")
  done < <(find "$directory" -mindepth 1 -maxdepth 1 -print0)
  expected=(${(o)expected})
  actual=(${(o)actual})
  local expected_list=${(j:, :)expected}
  local actual_list=${(j:, :)actual}
  [[ "${(j:,:)actual}" == "${(j:,:)expected}" ]] \
    || fail "${label} must contain exactly [${expected_list}]; found [${actual_list}]"
}

verify_localization_bundle() {
  local lproj_dir=$1 source_strings=$2 label=$3
  local strings_file="$lproj_dir/Localizable.strings"
  local -a actual=()
  local entry

  [[ -d "$lproj_dir" && ! -L "$lproj_dir" ]] \
    || fail "${label} localization directory is missing or not a directory: $lproj_dir"

  while IFS= read -r -d '' entry; do
    actual+=("${entry:t}")
  done < <(find "$lproj_dir" -mindepth 1 -maxdepth 1 -print0)
  actual=(${(o)actual})
  if (( ${#actual[@]} != 1 )) || [[ "${actual[1]}" != "Localizable.strings" ]]; then
    local actual_list=${(j:, :)actual}
    fail "${label} must contain exactly [Localizable.strings]; found [${actual_list}]"
  fi

  [[ -f "$strings_file" && ! -L "$strings_file" ]] \
    || fail "${label}/Localizable.strings must be a regular file, not a symlink"
  [[ -s "$strings_file" ]] \
    || fail "${label}/Localizable.strings is missing or empty"
  plutil -lint "$strings_file" >/dev/null 2>&1 \
    || fail "${label}/Localizable.strings failed syntax check"

  [[ -f "$source_strings" && ! -L "$source_strings" ]] \
    || fail "Source ${label}/Localizable.strings is missing: $source_strings"
  cmp -s "$strings_file" "$source_strings" \
    || fail "${label}/Localizable.strings does not match source table"
}

encode_url_component() {
  python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

is_installed_app_path() {
  local candidate=${1:A}
  local system_applications_dir=${KONTEXT_SMOKE_SYSTEM_APPLICATIONS_DIR:-/Applications}
  local -a installed_paths=(
    "$system_applications_dir/Kontext.app"
    "$HOME/Applications/Kontext.app"
  )
  local installed
  for installed in "${installed_paths[@]}"; do
    if [[ "$candidate" == "${installed:A}" ]]; then
      return 0
    fi
  done
  return 1
}

read_ipc_token() {
  local token_path=$1
  python3 - "$token_path" <<'PY'
import errno
import os
import re
import stat
import sys

path = sys.argv[1]
flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
if hasattr(os, "O_CLOEXEC"):
    flags |= os.O_CLOEXEC

try:
    fd = os.open(path, flags)
except FileNotFoundError:
    sys.exit(2)
except OSError as error:
    if error.errno == errno.ELOOP:
        print(f"IPC token file must not be a symlink: {path}", file=sys.stderr)
        sys.exit(3)
    print(f"Could not open IPC token file: {path}", file=sys.stderr)
    sys.exit(3)

try:
    st = os.fstat(fd)
    if not stat.S_ISREG(st.st_mode):
        print(f"IPC token file must be a regular file: {path}", file=sys.stderr)
        sys.exit(3)
    if st.st_uid != os.getuid():
        print(f"IPC token file must be owned by the current user: {path}", file=sys.stderr)
        sys.exit(3)
    mode = stat.S_IMODE(st.st_mode)
    if mode != 0o600:
        print(
            f"IPC token file must have 0600 permissions, got {mode:04o}: {path}",
            file=sys.stderr,
        )
        sys.exit(3)
    if st.st_size == 0:
        sys.exit(2)
    if st.st_size > 256:
        print(f"IPC token file is unexpectedly large: {path}", file=sys.stderr)
        sys.exit(3)
    chunks = []
    total = 0
    while True:
        chunk = os.read(fd, 256)
        if not chunk:
            break
        total += len(chunk)
        if total > 256:
            print(f"IPC token file is unexpectedly large: {path}", file=sys.stderr)
            sys.exit(3)
        chunks.append(chunk)
finally:
    os.close(fd)

raw = b"".join(chunks).decode("utf-8", errors="replace").strip()
if not re.fullmatch(r"[0-9a-fA-F]{64}", raw):
    sys.exit(2)

sys.stdout.write(raw)
PY
}

write_url_dispatcher_script() {
  local script_path=$1
  cat > "$script_path" <<'SWIFT'
import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: dispatch-url <app-path>\n", stderr)
    exit(2)
}

let appURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let rawInput = FileHandle.standardInput.readDataToEndOfFile()
guard let rawURL = String(data: rawInput, encoding: .utf8)?
    .trimmingCharacters(in: .whitespacesAndNewlines),
    !rawURL.isEmpty,
    let targetURL = URL(string: rawURL) else {
    fputs("Invalid URL on standard input\n", stderr)
    exit(2)
}

let configuration = NSWorkspace.OpenConfiguration()
configuration.activates = false
configuration.addsToRecentItems = false

final class DispatchState: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private var failed = false

    func finish(error: Error?) {
        lock.lock()
        failed = (error != nil)
        completed = true
        lock.unlock()
    }

    func snapshot() -> (completed: Bool, failed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (completed, failed)
    }
}

let state = DispatchState()
NSWorkspace.shared.open(
    [targetURL],
    withApplicationAt: appURL,
    configuration: configuration
) { _, error in
    state.finish(error: error)
}

let deadline = Date().addingTimeInterval(10)
while Date() < deadline {
    let status = state.snapshot()
    if status.completed {
        if status.failed {
            fputs("Could not dispatch URL to target application\n", stderr)
            exit(1)
        }
        exit(0)
    }
    RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
}

fputs("Timed out dispatching URL to target application\n", stderr)
exit(1)
SWIFT
}

dispatch_kontext_url() {
  local url=$1
  if [[ -z "$url_dispatcher_bin" ]]; then
    local url_dispatcher_script="$smoke_temp_root/dispatch-url.swift"
    url_dispatcher_bin="$smoke_temp_root/dispatch-url"
    write_url_dispatcher_script "$url_dispatcher_script"
    swiftc "$url_dispatcher_script" -o "$url_dispatcher_bin" >/dev/null 2>&1 || {
      url_dispatcher_bin=
      print -u2 "Could not compile URL dispatcher for smoke test"
      return 1
    }
  fi
  print -rn -- "$url" | "$url_dispatcher_bin" "$target_app_path" >/dev/null 2>&1 || {
    print -u2 "Could not dispatch a kontext URL to target application: $target_app_path"
    return 1
  }
}

pluginkit_lists_appex() {
  local listing=$1 expected_id=$2 expected_path=$3 helper_script=
  read -r -d '' helper_script <<'PY' || true
import os
import sys

expected_id, expected_path = sys.argv[1:]


def extract_extension_path(remainder):
    if "\t" in remainder:
        fields = [field.strip() for field in remainder.split("\t")]
        fields = [field for field in fields if field]
        if fields and fields[-1].startswith("/"):
            return fields[-1]
        return None

    trimmed = remainder.strip()
    if not trimmed:
        return None
    if trimmed.startswith("/"):
        return trimmed
    index = trimmed.find(" /")
    if index != -1:
        return trimmed[index + 1:]
    return None


def parse_extension_path(raw_line, bundle_id):
    trimmed = raw_line.strip(" \t")
    if not trimmed:
        return None

    if len(trimmed) >= 2 and trimmed[1] in (" ", "\t"):
        after_flag = trimmed[2:].lstrip(" \t")
    else:
        after_flag = trimmed

    if not after_flag.startswith(bundle_id):
        return None

    after_id = after_flag[len(bundle_id):]
    if not after_id:
        remainder = after_id
    elif after_id[0] == "(":
        close_paren = after_id.find(")")
        if close_paren == -1:
            return None
        after_paren = after_id[close_paren + 1:]
        if after_paren and after_paren[0] not in (" ", "\t"):
            return None
        remainder = after_paren
    elif after_id[0] in (" ", "\t"):
        remainder = after_id
    else:
        return None

    path = extract_extension_path(remainder)
    if path is None:
        return None
    return os.path.realpath(path)


expected_canonical = os.path.realpath(expected_path)
for line in sys.stdin.read().splitlines():
    if parse_extension_path(line, expected_id) == expected_canonical:
        sys.exit(0)
sys.exit(1)
PY
  print -r -- "$listing" | python3 -c "$helper_script" "$expected_id" "$expected_path"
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

if [[ "${KONTEXT_SMOKE_STATIC_ONLY:-0}" != "1" ]] && is_installed_app_path "$target_app_path"; then
  fail "Refusing to run full smoke test against an installed copy: $target_app_path (use KONTEXT_SMOKE_STATIC_ONLY=1 for static checks)"
fi

[[ -d "$target_app_path" ]] || fail "Application bundle is missing: $target_app_path"
[[ -x "$executable" ]] || fail "Application executable is not executable: $executable"
[[ -f "$appex_info_plist" ]] || fail "FinderSync Info.plist is missing: $appex_info_plist"
[[ -x "$appex_executable" ]] || fail "FinderSync executable is not executable: $appex_executable"

plutil -lint "$info_plist"
plutil -lint "$appex_info_plist"

canonical_feed_url="$release_project_url/releases/latest/download/appcast.xml"
bundle_identifier="dev.gotacat.Kontext"
appex_bundle_identifier="dev.gotacat.Kontext.FinderSync"
python3 - "$info_plist_path" "$info_plist" "$appex_info_plist" "$canonical_feed_url" \
  "$bundle_identifier" "$appex_bundle_identifier" <<'PY'
import base64
import plistlib
import re
import sys

(
    source_path, host_path, appex_path, canonical_feed_url,
    bundle_identifier, appex_bundle_identifier,
) = sys.argv[1:]


def fail(message):
    print(message, file=sys.stderr)
    sys.exit(1)


def type_name(value):
    return type(value).__name__


def load_plist(path, label):
    try:
        with open(path, "rb") as handle:
            data = plistlib.load(handle)
    except Exception as error:
        fail(f"{label} is not a valid plist: {error}")
    if type(data) is not dict:
        fail(f"{label} root must be a dictionary, got {type_name(data)}")
    return data


def require_str(plist, key, expected=None, *, label, message=None):
    if key not in plist:
        fail(message or f"{label} is missing string {key}")
    value = plist[key]
    if type(value) is not str:
        fail(f"{label} {key} must be a string, got {type_name(value)}")
    if expected is not None and value != expected:
        if message:
            fail(f"{message}: expected '{expected}', got '{value}'")
        fail(f"Unexpected {label} {key}: expected '{expected}', got '{value}'")
    return value


def require_bool(plist, key, expected, *, label, message):
    if key not in plist:
        fail(f"{label} is missing boolean {key}")
    value = plist[key]
    if type(value) is not bool:
        fail(f"{label} {key} must be a boolean, got {type_name(value)}")
    if value is not expected:
        fail(message)
    return value


def require_int(plist, key, *, label):
    if key not in plist:
        fail(f"{label} is missing integer {key}")
    value = plist[key]
    if type(value) is not int:
        fail(f"{label} {key} must be an integer, got {type_name(value)}")
    return value


source_info = load_plist(source_path, "Source Info.plist")
host_info = load_plist(host_path, "Host Info.plist")
appex_info = load_plist(appex_path, "FinderSync Info.plist")

require_str(
    host_info, "CFBundleIdentifier", bundle_identifier,
    label="Host Info.plist", message="Unexpected host CFBundleIdentifier",
)
require_str(
    host_info, "CFBundleDisplayName", "Kontext",
    label="Host Info.plist", message="Unexpected host CFBundleDisplayName",
)
require_str(
    host_info, "CFBundleExecutable", "Kontext",
    label="Host Info.plist", message="Host Info.plist must set CFBundleExecutable=Kontext",
)
require_str(
    host_info, "CFBundlePackageType", "APPL",
    label="Host Info.plist", message="Host Info.plist must set CFBundlePackageType=APPL",
)
require_bool(
    host_info, "LSUIElement", True,
    label="Host Info.plist", message="Host Info.plist must set LSUIElement=true",
)
require_str(
    host_info, "LSMinimumSystemVersion", "26.0",
    label="Host Info.plist", message="Host Info.plist LSMinimumSystemVersion must be 26.0",
)
require_str(
    host_info, "CFBundleIconFile", "Kontext.icns",
    label="Host Info.plist", message="Host Info.plist must set CFBundleIconFile=Kontext.icns",
)

url_types = host_info.get("CFBundleURLTypes")
schemes = []
if isinstance(url_types, list):
    for entry in url_types:
        if isinstance(entry, dict) and isinstance(entry.get("CFBundleURLSchemes"), list):
            for scheme in entry["CFBundleURLSchemes"]:
                if type(scheme) is str:
                    schemes.append(scheme)
if "kontext" not in schemes:
    fail("Host Info.plist CFBundleURLTypes must declare the kontext URL scheme")

for plist_obj, label in ((source_info, "Source Info.plist"), (host_info, "Packaged Info.plist")):
    feed = require_str(plist_obj, "SUFeedURL", label=label)
    if not feed.startswith("https://"):
        fail(f"{label} SUFeedURL must be served over HTTPS: {feed}")
    if feed != canonical_feed_url:
        fail(f"{label} SUFeedURL does not match canonical feed URL {canonical_feed_url}: {feed}")

source_key = require_str(source_info, "SUPublicEDKey", label="Source Info.plist")
packaged_key = require_str(host_info, "SUPublicEDKey", label="Packaged Info.plist")
key_pattern = re.compile(r"^[A-Za-z0-9+/]{43}=$")
for key_val, label in ((packaged_key, "Packaged Info.plist"), (source_key, "Source Info.plist")):
    if not key_pattern.match(key_val):
        fail(f"{label} SUPublicEDKey must be a 32-byte base64 Ed25519 public key")
    try:
        decoded = base64.b64decode(key_val, validate=True)
    except Exception:
        fail(f"{label} SUPublicEDKey is not valid base64")
    if len(decoded) != 32:
        fail(f"{label} SUPublicEDKey must decode to exactly 32 bytes, got {len(decoded)}")
if packaged_key != source_key:
    fail("SUPublicEDKey does not match Kontext-Info.plist")

require_bool(
    source_info, "SUEnableAutomaticChecks", True,
    label="Source Info.plist",
    message="Source Info.plist must enable SUEnableAutomaticChecks",
)
require_bool(
    host_info, "SUEnableAutomaticChecks", True,
    label="Packaged Info.plist",
    message="SUEnableAutomaticChecks must be true so automatic update checks stay enabled",
)

require_bool(
    source_info, "SUAutomaticallyUpdate", False,
    label="Source Info.plist",
    message="Source Info.plist must disable SUAutomaticallyUpdate so the user confirms installation",
)
require_bool(
    host_info, "SUAutomaticallyUpdate", False,
    label="Packaged Info.plist",
    message="SUAutomaticallyUpdate must be false so the user confirms installation",
)

require_bool(
    source_info, "SUVerifyUpdateBeforeExtraction", True,
    label="Source Info.plist",
    message="Source Info.plist must enable SUVerifyUpdateBeforeExtraction so updates are verified before unpacking",
)
require_bool(
    host_info, "SUVerifyUpdateBeforeExtraction", True,
    label="Packaged Info.plist",
    message="SUVerifyUpdateBeforeExtraction must be true so updates are verified before unpacking",
)

for plist_obj, label in ((source_info, "Source Info.plist"), (host_info, "Packaged Info.plist")):
    interval = require_int(plist_obj, "SUScheduledCheckInterval", label=label)
    if interval <= 0:
        fail(f"{label} SUScheduledCheckInterval must be a positive integer: {interval}")
    if interval != 86400:
        fail(f"{label} SUScheduledCheckInterval does not match required 86400: {interval}")

source_short_version = require_str(source_info, "CFBundleShortVersionString", label="Source Info.plist")
source_bundle_version = require_str(source_info, "CFBundleVersion", label="Source Info.plist")

require_str(
    host_info, "CFBundleShortVersionString", source_short_version,
    label="Host Info.plist",
    message="Host CFBundleShortVersionString does not match Kontext-Info.plist",
)
require_str(
    host_info, "CFBundleVersion", source_bundle_version,
    label="Host Info.plist",
    message="Host CFBundleVersion does not match Kontext-Info.plist",
)

require_str(
    appex_info, "CFBundleIdentifier", appex_bundle_identifier,
    label="FinderSync Info.plist",
    message="Unexpected FinderSync CFBundleIdentifier",
)
require_str(
    appex_info, "CFBundleExecutable", "KontextFinderSync",
    label="FinderSync Info.plist",
    message="FinderSync Info.plist must set CFBundleExecutable to KontextFinderSync",
)
require_str(
    appex_info, "CFBundlePackageType", "XPC!",
    label="FinderSync Info.plist",
    message="FinderSync Info.plist must set CFBundlePackageType to XPC!",
)
ns_extension = appex_info.get("NSExtension")
if type(ns_extension) is not dict:
    fail(f"FinderSync Info.plist NSExtension must be a dict, got {type_name(ns_extension)}")
require_str(
    ns_extension, "NSExtensionPointIdentifier", "com.apple.FinderSync",
    label="FinderSync Info.plist NSExtension",
    message="FinderSync Info.plist must set NSExtensionPointIdentifier to com.apple.FinderSync",
)
require_str(
    ns_extension, "NSExtensionPrincipalClass", "KontextFinderSync",
    label="FinderSync Info.plist NSExtension",
    message="FinderSync Info.plist must set NSExtensionPrincipalClass to KontextFinderSync",
)
require_str(
    appex_info, "LSMinimumSystemVersion", "26.0",
    label="FinderSync Info.plist",
    message="FinderSync Info.plist LSMinimumSystemVersion must be 26.0",
)
require_str(
    appex_info, "CFBundleShortVersionString", source_short_version,
    label="FinderSync Info.plist",
    message="FinderSync CFBundleShortVersionString does not match host",
)
require_str(
    appex_info, "CFBundleVersion", source_bundle_version,
    label="FinderSync Info.plist",
    message="FinderSync CFBundleVersion does not match host",
)
PY

assert_directory_entries "$resources_dir" "Host Contents/Resources" Kontext.icns ru.lproj en.lproj
assert_directory_entries "$appex_resources_dir" "FinderSync Contents/Resources" ru.lproj en.lproj
for language in ru en; do
  verify_localization_bundle \
    "$resources_dir/$language.lproj" \
    "$release_repo_root/Sources/Kontext/Resources/$language.lproj/Localizable.strings" \
    "Host $language.lproj"
  verify_localization_bundle \
    "$appex_resources_dir/$language.lproj" \
    "$release_repo_root/Sources/KontextFinderSync/Resources/$language.lproj/Localizable.strings" \
    "FinderSync $language.lproj"
done
[[ -s "$icon" ]] || fail "Application icon is missing or empty: $icon"

sparkle_framework="$target_app_path/Contents/Frameworks/Sparkle.framework"
[[ -d "$sparkle_framework" ]] \
  || fail "Sparkle.framework is missing from the bundle: $sparkle_framework"

executable_architectures=$(lipo -archs "$executable" 2>/dev/null) \
  || fail "Application executable is not a Mach-O binary: $executable"
[[ "$executable_architectures" == "arm64" ]] \
  || fail "Application executable must be arm64 only, got: $executable_architectures"
appex_architectures=$(lipo -archs "$appex_executable" 2>/dev/null) \
  || fail "FinderSync executable is not a Mach-O binary: $appex_executable"
[[ "$appex_architectures" == "arm64" ]] \
  || fail "FinderSync executable must be arm64 only, got: $appex_architectures"

smoke_temp_root=$(mktemp -d "${TMPDIR:-/tmp}/kontext-smoke.XXXXXX")
smoke_temp_root=${smoke_temp_root:A}
macho_candidates_file="$smoke_temp_root/macho-candidates.list"
python3 - "$target_app_path" "$executable" "$appex_executable" "$macho_candidates_file" <<'PY' || exit 1
import os
import stat
import sys

app_path, host_exec, appex_exec, output_path = sys.argv[1:5]
canonical_app = os.path.realpath(app_path)
canonical_prefix = canonical_app.rstrip("/") + "/"
skip_execs = {os.path.realpath(host_exec), os.path.realpath(appex_exec)}

PRIVATE_NAMES = {".claude", ".agents", ".git", "SKILL.md", "AGENTS.md", "CLAUDE.md"}
HEADER_DIRS = {"Headers", "PrivateHeaders", "Modules"}
HEADER_SUFFIXES = (".h", ".modulemap", ".swiftmodule", ".swiftinterface")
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
    failed_path = getattr(error, "filename", None) or app_path
    rel = os.path.relpath(failed_path, app_path)
    reject(f"Could not traverse bundle directory {rel}: {error}")


def check_entry(path, relative, is_dir, is_link):
    parts = relative.split("/")
    for component in parts:
        if component in PRIVATE_NAMES:
            reject(f"Bundle contains private file: {relative}")
    if any(component in HEADER_DIRS for component in parts):
        reject(f"Bundle contains Sparkle header material: {relative}")
    if relative.endswith(HEADER_SUFFIXES):
        reject(f"Bundle contains Sparkle header material: {relative}")
    if is_dir and not is_link and relative.endswith(".bundle"):
        reject(f"Bundle contains SwiftPM resource bundle: {relative}")
    if is_link:
        target = os.readlink(path)
        if os.path.isabs(target):
            reject(f"Bundle symlink must be relative: {relative} -> {target}")
        if not os.path.exists(path):
            reject(f"Bundle symlink is broken: {relative} -> {target}")
        resolved = os.path.realpath(path)
        if not (resolved == canonical_app or resolved.startswith(canonical_prefix)):
            reject(f"Bundle symlink escapes the bundle: {relative} -> {target}")


macho_paths = []
for root, dirs, files in os.walk(app_path, followlinks=False, onerror=on_walk_error):
    for name in sorted(dirs):
        full = os.path.join(root, name)
        rel = os.path.relpath(full, app_path)
        try:
            entry_stat = os.lstat(full)
        except OSError as error:
            reject(f"Could not stat bundle entry {rel}: {error}")
        mode = entry_stat.st_mode
        is_link = stat.S_ISLNK(mode)
        check_entry(full, rel, is_dir=True, is_link=is_link)
        if not is_link and not stat.S_ISDIR(mode):
            reject(f"Bundle contains unexpected special file: {rel}")
    for name in sorted(files):
        full = os.path.join(root, name)
        rel = os.path.relpath(full, app_path)
        try:
            entry_stat = os.lstat(full)
        except OSError as error:
            reject(f"Could not stat bundle entry {rel}: {error}")
        mode = entry_stat.st_mode
        is_link = stat.S_ISLNK(mode)
        check_entry(full, rel, is_dir=False, is_link=is_link)
        if is_link:
            continue
        if not stat.S_ISREG(mode):
            reject(f"Bundle contains unexpected special file: {rel}")
        if os.path.realpath(full) in skip_execs:
            continue
        fd = None
        try:
            fd = os.open(full, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                reject(f"Bundle contains unexpected special file: {rel}")
            with os.fdopen(fd, "rb") as handle:
                fd = None
                magic = handle.read(4)
        except OSError as error:
            reject(f"Could not read bundle file header {rel}: {error}")
        finally:
            if fd is not None:
                os.close(fd)
        if magic in MACHO_MAGICS:
            macho_paths.append(full)

with open(output_path, "wb") as handle:
    for path in macho_paths:
        handle.write(path.encode("utf-8") + b"\0")
PY

while IFS= read -r -d '' binary; do
  relative_binary=${binary#"$target_app_path"/}
  architectures=$(lipo -archs "$binary" 2>/dev/null) \
    || fail "Could not inspect Mach-O architectures for bundle binary: $relative_binary"
  [[ -n "$architectures" ]] \
    || fail "lipo returned empty architecture list for bundle binary: $relative_binary"
  [[ "$architectures" == "arm64" ]] \
    || fail "Bundle binary must be arm64 only: $relative_binary ($architectures)"
done < "$macho_candidates_file"

python3 - "$executable" "$appex_executable" <<'PY' || exit 1
import subprocess
import sys

host_exec, appex_exec = sys.argv[1:3]


def reject(message):
    print(message, file=sys.stderr)
    sys.exit(1)


def run_tool(args, description):
    try:
        result = subprocess.run(args, text=True, capture_output=True)
    except OSError as error:
        reject(f"Could not {description}: {error}")
    if result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip()
        suffix = f": {detail}" if detail else ""
        reject(f"Could not {description} (exit {result.returncode}){suffix}")
    return result.stdout


def parse_rpaths(output):
    rpaths = []
    current_cmd = None
    for raw_line in output.splitlines():
        line = raw_line.strip()
        if line.startswith("Load command "):
            current_cmd = None
        elif line.startswith("cmd "):
            current_cmd = line.split(None, 1)[1].strip()
        elif current_cmd == "LC_RPATH" and line.startswith("path "):
            value = line[len("path "):].strip()
            offset_index = value.rfind(" (offset ")
            if offset_index != -1 and value.endswith(")"):
                value = value[:offset_index]
            rpaths.append(value)
    return rpaths


def parse_linked_libraries(output):
    libraries = []
    for raw_line in output.splitlines():
        if not raw_line or not raw_line[0].isspace():
            continue
        entry = raw_line.strip()
        compat_index = entry.find(" (compatibility version ")
        if compat_index != -1:
            entry = entry[:compat_index]
        if entry:
            libraries.append(entry)
    return libraries


def links_sparkle(libraries):
    return any("Sparkle.framework" in lib for lib in libraries)


def is_forbidden_appex_rpath(rpath):
    normalized = rpath.rstrip("/")
    return normalized == "@executable_path/../Frameworks" or "sparkle" in rpath.lower()


host_rpaths = parse_rpaths(
    run_tool(
        ["otool", "-l", host_exec],
        f"inspect Mach-O load commands of host executable: {host_exec}",
    )
)
if "@executable_path/../Frameworks" not in host_rpaths:
    reject(
        "Host executable must declare LC_RPATH @executable_path/../Frameworks: "
        f"{host_exec}"
    )

host_libraries = parse_linked_libraries(
    run_tool(
        ["otool", "-L", host_exec],
        f"inspect linked libraries of host executable: {host_exec}",
    )
)
if not links_sparkle(host_libraries):
    reject(f"Host executable must link Sparkle.framework: {host_exec}")

appex_rpaths = parse_rpaths(
    run_tool(
        ["otool", "-l", appex_exec],
        f"inspect Mach-O load commands of FinderSync executable: {appex_exec}",
    )
)
forbidden_rpaths = [rpath for rpath in appex_rpaths if is_forbidden_appex_rpath(rpath)]
if forbidden_rpaths:
    reject(
        "FinderSync executable must not carry forbidden rpath "
        f"({', '.join(forbidden_rpaths)}): {appex_exec}"
    )

appex_libraries = parse_linked_libraries(
    run_tool(
        ["otool", "-L", appex_exec],
        f"inspect linked libraries of FinderSync executable: {appex_exec}",
    )
)
if links_sparkle(appex_libraries):
    reject(f"FinderSync executable must not link Sparkle.framework: {appex_exec}")

appex_symbols = [
    line.strip()
    for line in run_tool(
        ["nm", "-u", appex_exec],
        f"inspect undefined symbols of FinderSync executable: {appex_exec}",
    ).splitlines()
    if line.strip()
]
if "_NSExtensionMain" not in appex_symbols:
    reject(f"FinderSync executable does not import _NSExtensionMain: {appex_exec}")

forbidden_symbols = [sym for sym in appex_symbols if "NSAppleScript" in sym]
if forbidden_symbols:
    reject(
        "FinderSync executable must not reference NSAppleScript "
        f"({', '.join(forbidden_symbols)}): {appex_exec}"
    )
PY

entitlements_file="$smoke_temp_root/entitlements.plist"
codesign -d --entitlements :- "$appex_path" > "$entitlements_file" 2>/dev/null \
  || fail "Could not read entitlements from FinderSync extension: $appex_path"
[[ -s "$entitlements_file" ]] \
  || fail "FinderSync extension carries no entitlements: $appex_path"
python3 - "$entitlements_file" <<'PY'
import plistlib
import sys

sandbox_key = "com.apple.security.app-sandbox"
exception_key = "com.apple.security.temporary-exception.files.home-relative-path.read-only"
required_path = "/Library/Application Support/Kontext/"
expected_keys = {sandbox_key, exception_key}

try:
    with open(sys.argv[1], "rb") as handle:
        entitlements = plistlib.load(handle)
except Exception as error:
    print(f"FinderSync extension entitlements are not a valid plist: {error}", file=sys.stderr)
    sys.exit(1)

if not isinstance(entitlements, dict):
    print(
        "FinderSync extension entitlements must be a plist dictionary, "
        f"got {type(entitlements).__name__}",
        file=sys.stderr,
    )
    sys.exit(1)

unexpected_keys = sorted(set(entitlements.keys()) - expected_keys)
if unexpected_keys:
    print(
        "FinderSync extension entitlements contain unexpected keys: "
        + ", ".join(unexpected_keys),
        file=sys.stderr,
    )
    sys.exit(1)

sandbox_value = entitlements.get(sandbox_key)
if type(sandbox_value) is not bool or sandbox_value is not True:
    print(
        f"FinderSync extension entitlements must set {sandbox_key} to boolean true",
        file=sys.stderr,
    )
    sys.exit(1)

allowed_paths = entitlements.get(exception_key)
if (
    type(allowed_paths) is not list
    or len(allowed_paths) != 1
    or type(allowed_paths[0]) is not str
    or allowed_paths[0] != required_path
):
    print(
        "FinderSync extension entitlements must set "
        f"{exception_key} to a single-item string array containing only {required_path}",
        file=sys.stderr,
    )
    sys.exit(1)
PY

for sparkle_helper in "XPCServices/Downloader.xpc" "XPCServices/Installer.xpc" "Updater.app" "Autoupdate"; do
  helper_path="$sparkle_framework/Versions/B/$sparkle_helper"
  case "$sparkle_helper" in
    Autoupdate)
      [[ -f "$helper_path" && -x "$helper_path" ]] \
        || fail "Sparkle helper is missing or not executable: $helper_path"
      ;;
    *)
      [[ -d "$helper_path" ]] \
        || fail "Sparkle helper bundle is missing or not a directory: $helper_path"
      ;;
  esac
  helper_codesign_info=$(codesign -dv "$helper_path" 2>&1) \
    || fail "Could not inspect code signature of Sparkle helper: $helper_path"
  print -r -- "$helper_codesign_info" | grep -Eq 'flags=0x[0-9a-fA-F]+\(([^,)]+,)*runtime(,[^,)]+)*\)' \
    || fail "Sparkle helper must retain the hardened runtime flag: $helper_path"
done

autoupdate_path="$sparkle_framework/Versions/B/Autoupdate"
autoupdate_entitlements_file="$smoke_temp_root/autoupdate-entitlements.plist"
codesign -d --entitlements :- "$autoupdate_path" > "$autoupdate_entitlements_file" 2>/dev/null \
  || fail "Could not read entitlements from Sparkle Autoupdate helper: $autoupdate_path"
[[ -s "$autoupdate_entitlements_file" ]] \
  || fail "Sparkle Autoupdate helper carries no entitlements: $autoupdate_path"
python3 - "$autoupdate_entitlements_file" <<'PY'
import plistlib
import sys

key = "com.apple.application-identifier"
expected = "org.sparkle-project.Sparkle.Autoupdate"

try:
    with open(sys.argv[1], "rb") as handle:
        entitlements = plistlib.load(handle)
except Exception as error:
    print(
        f"Sparkle Autoupdate helper entitlements are not a valid plist: {error}",
        file=sys.stderr,
    )
    sys.exit(1)

if not isinstance(entitlements, dict) or entitlements.get(key) != expected:
    print(
        f"Sparkle Autoupdate helper must set {key} to {expected}",
        file=sys.stderr,
    )
    sys.exit(1)
PY

codesign --verify --deep --strict --verbose=2 "$target_app_path" \
  || fail "Code signature verification failed: $target_app_path"

if [[ "${KONTEXT_SMOKE_STATIC_ONLY:-0}" == "1" ]]; then
  print "Static checks passed: $target_app_path"
  exit 0
fi

smoke_data_dir="$smoke_temp_root/data"
instance_lock="$smoke_data_dir/$bundle_identifier.instance.lock"
if session_is_busy; then
  print -u2 "Another copy of Kontext already owns this smoke data directory (bundle $bundle_identifier)."
  print -u2 "Session lock is held: $instance_lock"
  exit 1
fi

launch_instance
primary_pid=$launched_pid
deadline=$((SECONDS + 10))
while true; do
  if ! require_owned_running "$primary_pid" "Application exited during smoke test: $target_app_path"; then
    exit 1
  fi
  if session_lock_held "$primary_pid"; then
    break
  fi
  if (( SECONDS >= deadline )); then
    fail "Application did not claim the user session lock: $instance_lock"
  fi
  sleep 0.1
done

launch_instance
second_pid=$launched_pid
deadline=$((SECONDS + 5))
while true; do
  case "$(process_classification "$second_pid")" in
    owned)
      if (( SECONDS >= deadline )); then
        fail "Second instance did not exit within 5 seconds: $second_pid"
      fi
      sleep 0.1
      ;;
    gone)
      break
      ;;
    *)
      fail "Cannot verify ownership of launched process $second_pid; refusing to signal or continue"
      ;;
  esac
done

if wait "$second_pid"; then
  second_status=0
else
  second_status=$?
fi
if (( second_status != 0 )); then
  fail "Second instance exited with status $second_status: $target_app_path"
fi
if ! require_owned_running "$primary_pid" "The original instance exited during smoke test: $target_app_path"; then
  exit 1
fi

token_file="$smoke_data_dir/ipc.token"
token=
deadline=$((SECONDS + 5))
while (( SECONDS < deadline )); do
  token_status=0
  candidate=$(read_ipc_token "$token_file") || token_status=$?
  if (( token_status == 0 )); then
    token=$candidate
    break
  elif (( token_status == 3 )); then
    exit 1
  fi
  sleep 0.1
done
[[ -n "$token" ]] || fail "Application did not create a valid IPC token: $token_file"

create_dir="$smoke_temp_root/create"
reject_dir="$smoke_temp_root/reject"
mkdir -p "$create_dir" "$reject_dir"

registered_app=1
"$lsregister_tool" -f "$target_app_path" >/dev/null 2>&1 \
  || fail "Could not register application with LaunchServices: $target_app_path"

create_url="kontext://run?action=createFile&target=$(encode_url_component "$create_dir")&template=md&token=$token"
dispatch_kontext_url "$create_url" || exit 1
if ! wait_for_file "$create_dir/Untitled.md"; then
  fail "Authenticated kontext://run createFile did not create Untitled.md in $create_dir"
fi
assert_directory_entries "$create_dir" "Smoke create directory after first createFile" "Untitled.md"
require_owned_running "$primary_pid" "Application exited while handling a kontext URL: $target_app_path" || exit 1

dispatch_kontext_url "$create_url" || exit 1
if ! wait_for_file "$create_dir/Untitled 2.md"; then
  fail "Authenticated kontext://run createFile did not create Untitled 2.md in $create_dir"
fi
assert_directory_entries "$create_dir" "Smoke create directory after second createFile" "Untitled.md" "Untitled 2.md"
require_owned_running "$primary_pid" "Application exited while handling a kontext URL: $target_app_path" || exit 1

bad_token=$(printf '0%.0s' {1..64})
reject_url="kontext://run?action=createFile&target=$(encode_url_component "$reject_dir")&template=md&token=$bad_token"
dispatch_kontext_url "$reject_url" || exit 1
sleep 1
if [[ -n "$(find "$reject_dir" -mindepth 1 -print -quit)" ]]; then
  fail "kontext://run with an invalid token created a file in $reject_dir"
fi
assert_directory_entries "$create_dir" "Smoke create directory after URL checks" "Untitled.md" "Untitled 2.md"
require_owned_running "$primary_pid" "Application exited while handling a kontext URL: $target_app_path" || exit 1

registered_appex=1
pluginkit -a "$appex_path" >/dev/null 2>&1 \
  || fail "Could not register Finder extension with pluginkit: $appex_path"
plugin_listing=$(pluginkit -m -v -D -i "$appex_bundle_identifier" 2>/dev/null) \
  || fail "Could not query pluginkit for $appex_bundle_identifier"
pluginkit_lists_appex "$plugin_listing" "$appex_bundle_identifier" "$appex_path" \
  || fail "pluginkit does not list the staged Finder extension: $appex_path"

pluginkit -r "$appex_path" >/dev/null 2>&1 || true
"$lsregister_tool" -u "$target_app_path" >/dev/null 2>&1 || true

deadline=$((SECONDS + 5))
while true; do
  plugin_listing=$(pluginkit -m -v -D -i "$appex_bundle_identifier" 2>/dev/null) \
    || fail "Could not query pluginkit for $appex_bundle_identifier"
  if ! pluginkit_lists_appex "$plugin_listing" "$appex_bundle_identifier" "$appex_path"; then
    break
  fi
  if (( SECONDS >= deadline )); then
    fail "Stale Finder extension registration remains in pluginkit: $appex_path"
  fi
  sleep 0.1
done
registered_appex=
registered_app=

require_owned_running "$primary_pid" "Application exited while handling a kontext URL: $target_app_path" || exit 1

print "Smoke test passed: $target_app_path"
