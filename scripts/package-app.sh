#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
configuration="${CONFIGURATION:-release}"
signing_mode="${ONEREADER_SIGNING_MODE:-adhoc}"
dist_dir="$repo_root/dist"
final_app_dir="$dist_dir/OneReader.app"
mkdir -p "$dist_dir"
package_dir="$(mktemp -d "$dist_dir/.package.XXXXXX")"
trap 'rm -rf "$package_dir"' EXIT
app_dir="$package_dir/OneReader.app"
contents_dir="$app_dir/Contents"
binary_dir="$contents_dir/MacOS"
resource_dir="$contents_dir/Resources"
staged_entitlements="$package_dir/entitlements.plist"

case "$signing_mode" in
  adhoc|developer-id|development)
    ;;
  *)
    echo "Unsupported ONEREADER_SIGNING_MODE: $signing_mode (expected adhoc, developer-id, or development)." >&2
    exit 1
    ;;
esac

swift build \
  --package-path "$repo_root" \
  --configuration "$configuration" \
  --product OneReaderApp

binary_path="$(swift build \
  --package-path "$repo_root" \
  --configuration "$configuration" \
  --show-bin-path)/OneReaderApp"

mkdir -p "$binary_dir" "$resource_dir"
cp "$binary_path" "$binary_dir/OneReader"
cp "$repo_root/Resources/Info.plist" "$contents_dir/Info.plist"
ONEREADER_CLOUDKIT_CONTAINER_ID="${ONEREADER_CLOUDKIT_CONTAINER_ID:-iCloud.io.github.zzqDeco.OneReader}" \
python3 - "$contents_dir/Info.plist" <<'PY'
import os
import plistlib
import sys
from pathlib import Path

plist_path = Path(sys.argv[1])
data = plistlib.loads(plist_path.read_bytes())
replacements = {
    "$(ONEREADER_CLOUDKIT_CONTAINER_ID)": os.environ["ONEREADER_CLOUDKIT_CONTAINER_ID"],
}

def expand(value):
    if isinstance(value, str):
        for token, resolved in replacements.items():
            value = value.replace(token, resolved)
        if "$(" in value:
            raise SystemExit(f"Unexpanded Xcode build variable in packaged Info.plist: {value!r}")
        return value
    if isinstance(value, list):
        return [expand(item) for item in value]
    if isinstance(value, dict):
        return {k: expand(v) for k, v in value.items()}
    return value

plist_path.write_bytes(plistlib.dumps(expand(data), fmt=plistlib.FMT_XML, sort_keys=True))
PY

xcrun actool \
  --compile "$resource_dir" \
  --platform macosx \
  --minimum-deployment-target 26.1 \
  --app-icon AppIcon \
  --output-partial-info-plist "$package_dir/assetcatalog_generated_info.plist" \
  "$repo_root/Resources/Assets.xcassets" >/dev/null
cp "$repo_root/Resources/AppIcon.icns" "$resource_dir/AppIcon.icns"
cp "$repo_root/Resources/PrivacyInfo.xcprivacy" "$resource_dir/PrivacyInfo.xcprivacy"
cp "$repo_root/LICENSE" "$resource_dir/LICENSE"
cp "$repo_root/THIRD_PARTY_NOTICES.md" "$resource_dir/THIRD_PARTY_NOTICES.md"
license_dir="$resource_dir/Licenses"
mkdir -p "$license_dir"

license_sources=(
  "GRDB.swift:.build/checkouts/GRDB.swift/LICENSE"
  "SwiftSoup:.build/checkouts/SwiftSoup/LICENSE"
  "ZIPFoundation:.build/checkouts/ZIPFoundation/LICENSE"
  "swift-cmark:.build/checkouts/swift-cmark/COPYING"
  "swift-markdown:.build/checkouts/swift-markdown/LICENSE.txt"
  "swift-markdown-NOTICE:.build/checkouts/swift-markdown/NOTICE.txt"
)

for entry in "${license_sources[@]}"; do
  name="${entry%%:*}"
  relative_path="${entry#*:}"
  source_path="$repo_root/$relative_path"
  test -f "$source_path"
  cp "$source_path" "$license_dir/$name.txt"
done
chmod +x "$binary_dir/OneReader"

entitlements_source="$repo_root/Resources/OneReader.entitlements"
if [[ -n "${ONEREADER_MACOS_PROVISIONING_PROFILE:-}" ]]; then
  if [[ "$signing_mode" == "adhoc" ]]; then
    echo "ONEREADER_MACOS_PROVISIONING_PROFILE cannot be combined with adhoc signing." >&2
    exit 1
  fi
  test -f "$ONEREADER_MACOS_PROVISIONING_PROFILE"
  cp "$ONEREADER_MACOS_PROVISIONING_PROFILE" "$contents_dir/embedded.provisionprofile"
  if [[ "$signing_mode" == "developer-id" ]]; then
    entitlements_source="${ONEREADER_MACOS_PACKAGE_ENTITLEMENTS:-$repo_root/Resources/OneReader-CloudKit-Production.entitlements}"
  else
    entitlements_source="${ONEREADER_MACOS_PACKAGE_ENTITLEMENTS:-$repo_root/Resources/OneReader-CloudKit.entitlements}"
  fi
elif [[ -n "${ONEREADER_MACOS_PACKAGE_ENTITLEMENTS:-}" ]]; then
  entitlements_source="$ONEREADER_MACOS_PACKAGE_ENTITLEMENTS"
fi

ONEREADER_CLOUDKIT_CONTAINER_ID="${ONEREADER_CLOUDKIT_CONTAINER_ID:-iCloud.io.github.zzqDeco.OneReader}" \
ONEREADER_MACOS_PROVISIONING_PROFILE="${ONEREADER_MACOS_PROVISIONING_PROFILE:-}" \
python3 - "$entitlements_source" "$staged_entitlements" "$contents_dir/Info.plist" <<'PY'
import os
import plistlib
import subprocess
import sys
from pathlib import Path

source_path = Path(sys.argv[1])
dest_path = Path(sys.argv[2])
info_plist_path = Path(sys.argv[3])
data = plistlib.loads(source_path.read_bytes())
bundle_id = plistlib.loads(info_plist_path.read_bytes())["CFBundleIdentifier"]
replacements = {
    "$(ONEREADER_CLOUDKIT_CONTAINER_ID)": os.environ["ONEREADER_CLOUDKIT_CONTAINER_ID"],
}

def expand(value):
    if isinstance(value, str):
        for token, resolved in replacements.items():
            value = value.replace(token, resolved)
        if "$(" in value:
            raise SystemExit(f"Unexpanded build variable in staged entitlements: {value!r}")
        return value
    if isinstance(value, list):
        return [expand(item) for item in value]
    if isinstance(value, dict):
        return {k: expand(v) for k, v in value.items()}
    return value

resolved = expand(data)

profile_env = os.environ.get("ONEREADER_MACOS_PROVISIONING_PROFILE", "").strip()
if profile_env:
    profile_path = Path(profile_env)
    decoded_bytes = None
    try:
        decoded_bytes = subprocess.check_output(
            ["security", "cms", "-D", "-i", str(profile_path)],
            stderr=subprocess.DEVNULL,
        )
    except Exception:
        raw = profile_path.read_bytes()
        start = raw.find(b"<plist")
        end = raw.find(b"</plist>", start)
        if start != -1 and end != -1:
            decoded_bytes = raw[start : end + len(b"</plist>")]
    if not decoded_bytes:
        raise SystemExit(f"Unable to decode macOS provisioning profile plist: {profile_path}")
    profile = plistlib.loads(decoded_bytes)
    profile_entitlements = profile.get("Entitlements", {})
    if not isinstance(profile_entitlements, dict):
        raise SystemExit("Provisioning profile is missing Entitlements dictionary.")

    team_id = profile_entitlements.get("com.apple.developer.team-identifier")
    app_id = profile_entitlements.get("com.apple.application-identifier")
    if not isinstance(team_id, str) or not team_id:
        raise SystemExit("Provisioning profile is missing com.apple.developer.team-identifier.")
    expected_app_id = f"{team_id}.{bundle_id}"
    if app_id != expected_app_id:
        raise SystemExit(
            f"Provisioning profile com.apple.application-identifier ({app_id!r}) "
            f"does not match expected {expected_app_id!r}."
        )
    resolved["com.apple.developer.team-identifier"] = team_id
    resolved["com.apple.application-identifier"] = app_id
    keychain_groups = profile_entitlements.get("keychain-access-groups")
    if isinstance(keychain_groups, list) and keychain_groups:
        resolved["keychain-access-groups"] = keychain_groups

dest_path.write_bytes(plistlib.dumps(resolved, fmt=plistlib.FMT_XML, sort_keys=True))
PY

plutil -lint "$contents_dir/Info.plist"
plutil -lint "$resource_dir/PrivacyInfo.xcprivacy"
plutil -lint "$staged_entitlements"
test -x "$binary_dir/OneReader"
test -f "$resource_dir/Assets.car"
test -f "$resource_dir/PrivacyInfo.xcprivacy"
test -f "$resource_dir/LICENSE"
test -f "$resource_dir/THIRD_PARTY_NOTICES.md"
test -n "$(find "$license_dir" -type f -print -quit)"

resolve_signing_identity() {
  local prefix="$1"
  local explicit="${2:-}"
  if [[ -n "$explicit" ]]; then
    printf '%s\n' "$explicit"
    return 0
  fi
  local matches
  matches="$(security find-identity -v -p codesigning | sed -n "s/.*\"\\(${prefix}[^\"]*\\)\".*/\\1/p")"
  local count
  count="$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d ' ')"
  if [[ "$count" != "1" ]]; then
    echo "Expected exactly 1 valid '${prefix}' signing identity (found $count); set ONEREADER_DEVELOPER_ID_IDENTITY or ONEREADER_SIGNING_IDENTITY explicitly." >&2
    exit 1
  fi
  printf '%s\n' "$matches" | sed '/^$/d'
}

case "$signing_mode" in
  adhoc)
    codesign --force --options runtime --sign - --entitlements "$staged_entitlements" "$app_dir"
    ;;
  developer-id)
    identity="$(resolve_signing_identity "Developer ID Application:" "${ONEREADER_DEVELOPER_ID_IDENTITY:-${ONEREADER_SIGNING_IDENTITY:-}}")"
    codesign --force --options runtime --timestamp --sign "$identity" --entitlements "$staged_entitlements" "$app_dir"
    ;;
  development)
    identity="$(resolve_signing_identity "Apple Development:" "${ONEREADER_SIGNING_IDENTITY:-}")"
    codesign --force --options runtime --timestamp --sign "$identity" --entitlements "$staged_entitlements" "$app_dir"
    ;;
esac

codesign --verify --deep --strict "$app_dir"

rm -rf "$final_app_dir"
mv "$app_dir" "$final_app_dir"
echo "Packaged $final_app_dir (signing=$signing_mode)"
