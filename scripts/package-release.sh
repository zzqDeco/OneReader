#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dist_dir="$repo_root/dist"
app_dir="$dist_dir/OneReader.app"
info_plist="$repo_root/Resources/Info.plist"
release_metadata="$repo_root/Resources/ReleaseMetadata.plist"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info_plist")"
tag="${RELEASE_TAG:-v$version}"
commit="$(git -C "$repo_root" rev-parse HEAD)"
notarize_requested="${ONEREADER_NOTARIZE:-0}"

test -d "$app_dir"
codesign --verify --deep --strict "$app_dir"
plutil -lint "$release_metadata" >/dev/null

codesign_details="$(codesign -dv "$app_dir" 2>&1)"
if printf '%s\n' "$codesign_details" | grep -q 'Authority=Developer ID Application:'; then
  signing_kind="developer-id"
elif printf '%s\n' "$codesign_details" | grep -q 'Authority=Apple Development:'; then
  signing_kind="development"
else
  signing_kind="ad-hoc"
fi

if [[ "$notarize_requested" == "1" && "$signing_kind" != "developer-id" ]]; then
  echo "ONEREADER_NOTARIZE=1 requires a Developer ID Application signed OneReader.app (found $signing_kind)." >&2
  exit 1
fi

submit_notary() {
  local target="$1"
  local -a auth_args=()
  if [[ -n "${ONEREADER_NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
    auth_args=(--keychain-profile "$ONEREADER_NOTARY_KEYCHAIN_PROFILE")
  elif [[ -n "${APP_STORE_CONNECT_API_KEY_PATH:-}" && -n "${APP_STORE_CONNECT_API_KEY_ID:-}" && -n "${APP_STORE_CONNECT_API_ISSUER_ID:-}" ]]; then
    auth_args=(
      --key "$APP_STORE_CONNECT_API_KEY_PATH"
      --key-id "$APP_STORE_CONNECT_API_KEY_ID"
      --issuer "$APP_STORE_CONNECT_API_ISSUER_ID"
    )
  else
    echo "ONEREADER_NOTARIZE=1 requires ONEREADER_NOTARY_KEYCHAIN_PROFILE or APP_STORE_CONNECT_API_KEY_{PATH,ID,ISSUER_ID}." >&2
    exit 1
  fi

  local response_json
  response_json="$(xcrun notarytool submit "$target" "${auth_args[@]}" --wait --output-format json)"
  local parsed status submission_id
  parsed="$(python3 -c '
import json, sys
data = json.loads(sys.stdin.read())
print(data.get("status", ""))
print(data.get("id", ""))
' <<< "$response_json")"
  status="$(printf '%s\n' "$parsed" | sed -n '1p')"
  submission_id="$(printf '%s\n' "$parsed" | sed -n '2p')"
  if [[ "$status" != "Accepted" ]]; then
    echo "Apple notarization failed for $target (status=${status:-unknown}, id=${submission_id:-unknown})." >&2
    if [[ -n "$submission_id" ]]; then
      xcrun notarytool log "$submission_id" "${auth_args[@]}" >&2 || true
    fi
    exit 1
  fi
}

notarized_bool="false"
if [[ "$notarize_requested" == "1" ]]; then
  base_name="OneReader-v${version}-macos"
  volume_name="OneReader $version"
else
  base_name="OneReader-v${version}-macos-developer-preview"
  volume_name="OneReader $version Developer Preview"
fi

zip_name="$base_name.zip"
dmg_name="$base_name.dmg"
manifest_name="release-manifest.json"
zip_path="$dist_dir/$zip_name"
dmg_path="$dist_dir/$dmg_name"
manifest_path="$dist_dir/$manifest_name"
staging_dir="$(mktemp -d "$dist_dir/.release-staging.XXXXXX")"
dmg_staging="$staging_dir/dmg"
manifest_plist="$staging_dir/manifest.plist"
pre_notary_zip="$staging_dir/OneReader-prenotary.zip"
mkdir -p "$dmg_staging"
trap 'rm -rf "$staging_dir" 2>/dev/null || true' EXIT

rm -f "$zip_path" "$dmg_path" "$manifest_path" \
  "$zip_path.sha256" "$dmg_path.sha256" "$manifest_path.sha256"

if [[ "$notarize_requested" == "1" ]]; then
  ditto -c -k --sequesterRsrc --keepParent "$app_dir" "$pre_notary_zip"
  submit_notary "$pre_notary_zip"
  xcrun stapler staple "$app_dir"
  xcrun stapler validate "$app_dir"
  spctl -a -vvv -t exec "$app_dir"
fi

ditto -c -k --sequesterRsrc --keepParent "$app_dir" "$zip_path"
ditto "$app_dir" "$dmg_staging/OneReader.app"
ln -s /Applications "$dmg_staging/Applications"
hdiutil create \
  -volname "$volume_name" \
  -srcfolder "$dmg_staging" \
  -ov \
  -format UDZO \
  "$dmg_path" >/dev/null

if [[ "$notarize_requested" == "1" ]]; then
  submit_notary "$dmg_path"
  xcrun stapler staple "$dmg_path"
  xcrun stapler validate "$dmg_path"
  spctl -a -vvv -t open --context context:primary-signature "$dmg_path"
  notarized_bool="true"
fi

zip_digest="$(shasum -a 256 "$zip_path" | awk '{print $1}')"
dmg_digest="$(shasum -a 256 "$dmg_path" | awk '{print $1}')"
lock_digest="$(shasum -a 256 "$repo_root/Package.resolved" | awk '{print $1}')"
license_digest="$(shasum -a 256 "$repo_root/LICENSE" | awk '{print $1}')"
notices_digest="$(shasum -a 256 "$repo_root/THIRD_PARTY_NOTICES.md" | awk '{print $1}')"
swift_version="$(swift --version 2>/dev/null | head -n 1)"
xcode_version="$(xcodebuild -version | paste -sd ';' -)"
manifest_schema="$(/usr/libexec/PlistBuddy -c 'Print :ManifestSchemaVersion' "$release_metadata")"
database_schema="$(/usr/libexec/PlistBuddy -c 'Print :DatabaseSchemaVersion' "$release_metadata")"
adapter_schema="$(/usr/libexec/PlistBuddy -c 'Print :AdapterSchemaVersion' "$release_metadata")"
agent_schema="$(/usr/libexec/PlistBuddy -c 'Print :AgentRuntimeSchemaVersion' "$release_metadata")"

plutil -create xml1 "$manifest_plist"
plutil -insert manifestSchemaVersion -integer "$manifest_schema" "$manifest_plist"
plutil -insert tag -string "$tag" "$manifest_plist"
plutil -insert commit -string "$commit" "$manifest_plist"
plutil -insert version -string "$version" "$manifest_plist"
plutil -insert swift -string "$swift_version" "$manifest_plist"
plutil -insert xcode -string "$xcode_version" "$manifest_plist"
plutil -insert dependencyLockSHA256 -string "$lock_digest" "$manifest_plist"
plutil -insert license -string "Apache-2.0" "$manifest_plist"
plutil -insert licenseSHA256 -string "$license_digest" "$manifest_plist"
plutil -insert thirdPartyNoticesSHA256 -string "$notices_digest" "$manifest_plist"
plutil -insert databaseSchemaVersion -integer "$database_schema" "$manifest_plist"
plutil -insert adapterSchemaVersion -integer "$adapter_schema" "$manifest_plist"
plutil -insert agentRuntimeSchemaVersion -integer "$agent_schema" "$manifest_plist"
plutil -insert signing -string "$signing_kind" "$manifest_plist"
plutil -insert sandboxed -bool true "$manifest_plist"
plutil -insert notarized -bool "$notarized_bool" "$manifest_plist"
plutil -insert artifacts -dictionary "$manifest_plist"
plutil -insert artifacts.zip -dictionary "$manifest_plist"
plutil -insert artifacts.zip.filename -string "$zip_name" "$manifest_plist"
plutil -insert artifacts.zip.sha256 -string "$zip_digest" "$manifest_plist"
plutil -insert artifacts.dmg -dictionary "$manifest_plist"
plutil -insert artifacts.dmg.filename -string "$dmg_name" "$manifest_plist"
plutil -insert artifacts.dmg.sha256 -string "$dmg_digest" "$manifest_plist"
plutil -convert json -o "$manifest_path" "$manifest_plist"

(
  cd "$dist_dir"
  shasum -a 256 "$zip_name" >"$zip_name.sha256"
  shasum -a 256 "$dmg_name" >"$dmg_name.sha256"
  shasum -a 256 "$manifest_name" >"$manifest_name.sha256"
)

echo "Packaged release artifacts in $dist_dir (signing=$signing_kind, notarized=$notarized_bool)."
