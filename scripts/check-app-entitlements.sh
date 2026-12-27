#!/usr/bin/env bash
set -euo pipefail

mode="app"
if [[ "${1:-}" == "--plist" ]]; then
  mode="plist"
  shift
fi
input="${1:?usage: check-app-entitlements.sh [--plist] <app-or-plist>}"
temporary=""
if [[ "$mode" == "app" ]]; then
  temporary="$(mktemp "${TMPDIR:-/tmp}/OneReaderEntitlements.XXXXXX")"
  trap 'find "$temporary" -delete 2>/dev/null || true' EXIT
  codesign -d --entitlements :- "$input" >"$temporary" 2>/dev/null
  plist="$temporary"

  privacy_manifest="$input/Contents/Resources/PrivacyInfo.xcprivacy"
  if [[ ! -f "$privacy_manifest" ]]; then
    echo "Packaged app is missing Contents/Resources/PrivacyInfo.xcprivacy" >&2
    exit 1
  fi
  plutil -lint "$privacy_manifest" >/dev/null

  if [[ ! -f "$input/Contents/Resources/Assets.car" ]]; then
    echo "Packaged app is missing compiled Contents/Resources/Assets.car" >&2
    exit 1
  fi

  codesign_details="$(codesign -dv "$input" 2>&1)"
  if ! printf '%s\n' "$codesign_details" | grep -Eq 'flags=.*runtime'; then
    echo "Packaged app does not have Hardened Runtime enabled." >&2
    exit 1
  fi
else
  plist="$input"
fi

plutil -lint "$plist" >/dev/null
assert_true() {
  local key="$1"
  local value
  value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2>/dev/null || true)"
  if [[ "$value" != "true" ]]; then
    echo "Required entitlement is missing or false: $key" >&2
    exit 1
  fi
}

assert_true "com.apple.security.app-sandbox"
assert_true "com.apple.security.network.client"
assert_true "com.apple.security.files.user-selected.read-write"

if [[ "$mode" == "app" ]]; then
  if /usr/libexec/PlistBuddy -c "Print :com.apple.developer.icloud-services" "$plist" >/dev/null 2>&1; then
    if [[ ! -f "$input/Contents/embedded.provisionprofile" ]]; then
      echo "CloudKit-entitled macOS app is missing Contents/embedded.provisionprofile" >&2
      exit 1
    fi
    app_id="$(/usr/libexec/PlistBuddy -c "Print :com.apple.application-identifier" "$plist" 2>/dev/null || true)"
    team_id="$(/usr/libexec/PlistBuddy -c "Print :com.apple.developer.team-identifier" "$plist" 2>/dev/null || true)"
    if [[ -z "$app_id" || -z "$team_id" ]]; then
      echo "CloudKit-entitled macOS app is missing com.apple.application-identifier or com.apple.developer.team-identifier." >&2
      exit 1
    fi
  fi
fi

# Notes export needs write access to a user-selected directory, never a blanket
# filesystem exception or automatic access to a user's media/download folders.
for key in \
  com.apple.security.temporary-exception.files.absolute-path.read-write \
  com.apple.security.temporary-exception.files.home-relative-path.read-write \
  com.apple.security.files.downloads.read-write \
  com.apple.security.assets.movies.read-write \
  com.apple.security.assets.music.read-write \
  com.apple.security.assets.pictures.read-write; do
  if /usr/libexec/PlistBuddy -c "Print :$key" "$plist" >/dev/null 2>&1; then
    echo "Packaged app unexpectedly has broad write access: $key" >&2
    exit 1
  fi
done

echo "Sandbox entitlement validation passed."
