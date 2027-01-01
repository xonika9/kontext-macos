#!/bin/zsh

set -euo pipefail

source "${0:A:h}/release-metadata.sh"

require_command ditto
require_command hdiutil
require_calendar_version
require_matching_extension_version
require_packaged_app_version "$app_path"
KONTEXT_SMOKE_STATIC_ONLY=1 "$release_repo_root/scripts/smoke-test-app.sh" "$app_path"

staging_root=$(mktemp -d "${TMPDIR:-/tmp}/kontext-dmg.XXXXXX")
cleanup() {
  rm -rf "$staging_root"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

content_dir="$staging_root/content"
staged_dmg="$staging_root/$dmg_name"
install -d "$content_dir"

ditto "$app_path" "$content_dir/Kontext.app"
ln -s /Applications "$content_dir/Applications"

hdiutil create \
  -volname "Kontext $display_version" \
  -srcfolder "$content_dir" \
  -fs HFS+ \
  -format ULMO \
  -quiet \
  "$staged_dmg"

hdiutil verify -quiet "$staged_dmg"

install -d "$release_dir"
mv -f "$staged_dmg" "$dmg_path"

print "Built $dmg_path"
