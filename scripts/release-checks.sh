#!/bin/zsh

set -euo pipefail

source "${0:A:h}/release-metadata.sh"

guards_only=0
while (( $# > 0 )); do
  case "$1" in
    --guards-only)
      guards_only=1
      ;;
    *)
      fail "Unknown option: $1 (usage: scripts/release-checks.sh [--guards-only])"
      ;;
  esac
  shift
done

step() {
  print "\n=== $1 ==="
}

step "no secrets in the working tree"
secret_grep_args=()
for pattern in "${secret_token_patterns[@]}"; do
  secret_grep_args+=(-e "$pattern")
done
set +e
secret_hits=$(git -C "$release_repo_root" grep -lIE --untracked \
  "${secret_grep_args[@]}" \
  -- . 2>/dev/null)
secret_status=$?
set -e
(( secret_status <= 1 )) \
  || fail "The secret scan could not run (exit $secret_status)."
[[ -z "$secret_hits" ]] || {
  print -u2 "The working tree contains something that looks like a secret:"
  print -u2 "$secret_hits"
  exit 1
}

command -v python3 >/dev/null 2>&1 \
  || fail "The repository hygiene scanner is missing: python3"
set +e
hygiene_hits=$(python3 - "$release_repo_root" "$public_ed_key" <<'PY'
import base64
import binascii
import hashlib
from pathlib import Path
import re
import subprocess
import sys

repo_root = Path(sys.argv[1])
canonical_public_key = sys.argv[2]

ALLOWED_TEST_PUBLIC_KEY_SHA256 = {
    "scripts/test-release-scripts.py": {
        "23ac2a78d1b81bd17e170abb39d27f2f48ca77852103bc0ae455c068a528e05a",
        "c86d576737a9f34fe146e2ccd0e9faa515f244357804f7976169c9dbb783c4eb",
    },
}
SPARKLE_PRIVATE_KEY_BYTES = 32
SPARKLE_LEGACY_PRIVATE_KEY_BYTES = 96
ALLOWED_HOME_PLACEHOLDERS = {"example", "user", "username", "shared"}

BASE64_KEY_RE = re.compile(
    r"(?<![A-Za-z0-9+/])([A-Za-z0-9+/]{43}=|[A-Za-z0-9+/]{128})(?![A-Za-z0-9+/=])"
)
LOCAL_HOME_PATH_RE = re.compile(r"(?<![A-Za-z0-9_.-])/Users/([A-Za-z0-9._-]+)/")


def decode_base64(token):
    try:
        return base64.b64decode(token, validate=True)
    except (binascii.Error, ValueError):
        return None


canonical_public_key_bytes = decode_base64(canonical_public_key)

listed = subprocess.run(
    ["git", "-C", str(repo_root), "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
    capture_output=True,
)
if listed.returncode != 0:
    sys.exit(2)

findings = []
for raw_rel in listed.stdout.split(b"\0"):
    if not raw_rel:
        continue
    rel_path = raw_rel.decode("utf-8", errors="surrogateescape")
    full_path = repo_root / rel_path
    if full_path.is_symlink() or not full_path.is_file():
        continue
    data = full_path.read_bytes()
    if b"\x00" in data[:8192]:
        continue
    text = data.decode("utf-8", errors="replace")
    allowed_for_file = ALLOWED_TEST_PUBLIC_KEY_SHA256.get(rel_path, set())

    for lineno, line in enumerate(text.splitlines(), 1):
        key_flagged = False
        for match in BASE64_KEY_RE.finditer(line):
            token = match.group(1)
            if token == canonical_public_key:
                continue
            if allowed_for_file and hashlib.sha256(token.encode("ascii")).hexdigest() in allowed_for_file:
                continue
            if len(token) == 128 and token.isalpha() and not token.isupper():
                continue
            decoded = decode_base64(token)
            if decoded is None or len(decoded) not in (
                SPARKLE_PRIVATE_KEY_BYTES, SPARKLE_LEGACY_PRIVATE_KEY_BYTES
            ):
                continue
            if canonical_public_key_bytes is not None and decoded == canonical_public_key_bytes:
                continue
            key_flagged = True
            break
        if key_flagged:
            findings.append(f"{rel_path}:{lineno}: private-key-export")

        path_flagged = False
        for match in LOCAL_HOME_PATH_RE.finditer(line):
            username = match.group(1)
            if username.lower() in ALLOWED_HOME_PLACEHOLDERS:
                continue
            path_flagged = True
            break
        if path_flagged:
            findings.append(f"{rel_path}:{lineno}: local-home-path")

if findings:
    print("\n".join(findings))
    sys.exit(1)
PY
)
hygiene_status=$?
set -e
if (( hygiene_status == 2 )); then
  fail "The repository hygiene scan could not run."
elif (( hygiene_status != 0 )); then
  print -u2 "The working tree contains disallowed private-key exports or local home paths:"
  print -u2 "$hygiene_hits"
  exit 1
fi
print "no key, token, or local path patterns found"

if (( guards_only )); then
  step "version metadata"
  require_calendar_version
  require_matching_extension_version
  extract_release_notes >/dev/null || exit 1
  print "$canonical_version metadata is consistent"
  print "\nStatic release guards passed for $canonical_version"
  exit 0
fi

step "release script tests"
(cd "$release_repo_root" && python3 scripts/test-release-scripts.py)

step "version consistency"
require_calendar_version
require_matching_extension_version
require_strictly_increasing_version || exit 1
extract_release_notes >/dev/null || exit 1
print "$canonical_version is consistent"

step "swift build"
(cd "$release_repo_root" && swift build)

step "swift test"
(cd "$release_repo_root" && swift test)

step "package"
"$release_repo_root/scripts/package-app.sh"

step "smoke test"
KONTEXT_SMOKE_STATIC_ONLY=0 "$release_repo_root/scripts/smoke-test-app.sh" "$app_path"

step "release artifacts"
"$release_repo_root/scripts/build-release-artifacts.sh"

print "\nAll release checks passed for $canonical_version"
