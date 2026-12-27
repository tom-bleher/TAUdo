#!/bin/zsh
# Checks the Firefox extension, and with --publish has Mozilla sign it and uploads it to GitHub.
#   scripts/extension.sh             lint
#   scripts/extension.sh --publish   sign (unlisted) and upload to the release "extension"
#
# The app's "Install Firefox extension…" and Firefox's own updates both use that release, so publish the extension
# before an app version that needs it (and set BrowserHost.isPublished in that version). Mozilla signs each version once: bump "version" in extension/manifest.json.
# Signing needs WEB_EXT_API_KEY and WEB_EXT_API_SECRET from https://addons.mozilla.org/developers/addon/api/key/
set -euo pipefail
cd "${0:A:h:h}"
die() { print -u2 "error: $*"; exit 1 }
webext=(npx -y web-ext@10)
$webext lint --source-dir extension --self-hosted
[[ "${1:-}" == --publish ]] || exit 0

[[ -n "${WEB_EXT_API_KEY:-}" && -n "${WEB_EXT_API_SECRET:-}" ]] || die "set WEB_EXT_API_KEY and WEB_EXT_API_SECRET"
[[ -z "$(git status --porcelain extension)" ]] || die "commit your changes to extension/ first"
gh auth status >/dev/null 2>&1 || die "gh isn't logged in (gh auth login)"
version=$(plutil -extract version raw extension/manifest.json)
id=$(plutil -extract browser_specific_settings.gecko.id raw extension/manifest.json)
url=https://github.com/tom-bleher/TAUdo/releases/download/extension
out=dist/extension/$version
[[ ! -e "$out" ]] || die "$out exists: bump the version in extension/manifest.json"

$webext sign --source-dir extension --channel unlisted --artifacts-dir "$out"
mv "$out"/*.xpi(om[1]) "$out/taudo.xpi"
cat > "$out/updates.json" <<EOF
{"addons": {"$id": {"updates": [{"version": "$version", "update_link": "$url/taudo.xpi",
  "update_hash": "sha256:$(shasum -a 256 "$out/taudo.xpi" | cut -d' ' -f1)"}]}}}
EOF
# A pre-release, so the app's update feed (the latest release) stays the app's.
gh release view extension >/dev/null 2>&1 || gh release create extension --prerelease --title "Firefox extension" \
  --notes "Installed from TAUdo › Settings › Moodle. Firefox keeps it up to date."
gh release upload extension "$out/taudo.xpi" "$out/updates.json" --clobber
print "published the extension, version $version"
