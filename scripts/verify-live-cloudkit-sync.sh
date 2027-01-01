#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
local_xcconfig="$repo_root/Config/Local.xcconfig"

team_id="${ONEREADER_DEVELOPMENT_TEAM:-}"
if [[ -z "$team_id" && -f "$local_xcconfig" ]]; then
  team_id="$(sed -n 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*\([A-Z0-9]\{10\}\)[[:space:]]*$/\1/p' "$local_xcconfig" | head -n 1)"
fi
if [[ -z "$team_id" ]]; then
  echo "Set ONEREADER_DEVELOPMENT_TEAM or run scripts/setup-local-signing.sh --team <PAID_TEAM_ID> first." >&2
  exit 1
fi

device_listing="$(xcrun devicectl list devices --columns UDID Identifier Fidelity Platform State 2>/dev/null || xcrun devicectl list devices --columns Identifier Reality Platform State)"
device_id="${ONEREADER_IOS_DEVICE_ID:-}"
if [[ -z "$device_id" ]]; then
  device_id="$(printf '%s\n' "$device_listing" | awk '$0 ~ /physical/ && $0 ~ /iOS/ && $0 !~ /unavailable/ && $0 ~ /(available|connected)/ {
    for (i = 1; i <= NF; i++) {
      if ($i ~ /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}$/ || $i ~ /^[0-9A-Fa-f]{40}$/) { print $i; exit }
    }
  }')"
fi
if [[ -z "$device_id" ]]; then
  echo "No connected/available physical iOS device detected. Set ONEREADER_IOS_DEVICE_ID." >&2
  exit 1
fi

device_line="$(printf '%s\n' "$device_listing" | awk -v id="$device_id" 'index($0, id) > 0 && $0 !~ /unavailable/ && $0 ~ /(available|connected)/')"
if [[ -z "$device_line" || "$device_line" != *"physical"* || "$device_line" != *"iOS"* ]]; then
  echo "Refusing to run: $device_id is not a connected, available physical iOS/iPadOS device." >&2
  exit 1
fi

run_id="${ONEREADER_LIVE_CLOUDKIT_RUN_ID:-$(date -u +%Y%m%dT%H%M%SZ)}"
container_id="${ONEREADER_CLOUDKIT_CONTAINER_ID:-iCloud.io.github.zzqDeco.OneReader}"
mac_derived="$repo_root/.onereader/DerivedData-LiveCloudKit-macOS"
ios_derived="$repo_root/.onereader/DerivedData-LiveCloudKit-iOS"
log_dir="$repo_root/.onereader/acceptance/live-cloudkit/$run_id"
mkdir -p "$log_dir"

echo "=== Live Mac <-> iPhone CloudKit Sync Verification ==="
echo "Run ID:      $run_id"
echo "Container:   $container_id"
echo "Zone:        OneReaderLiveAcceptance_$run_id"
echo "iOS Device:  $device_id"

echo "[1/5] Building CloudKit-signed OneReader-macOS (Automatic Signing)..."
xcodebuild \
  -project "$repo_root/OneReader.xcodeproj" \
  -scheme OneReader-macOS \
  -configuration Debug \
  -derivedDataPath "$mac_derived" \
  -skipMacroValidation \
  -onlyUsePackageVersionsFromResolvedFile \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$team_id" \
  CODE_SIGN_STYLE=Automatic \
  ONEREADER_CLOUDKIT_ENABLED=YES \
  ONEREADER_CLOUDKIT_CONTAINER_ID="$container_id" \
  ONEREADER_MACOS_ENTITLEMENTS=Resources/OneReader-CloudKit.entitlements \
  build 2>&1 | tee "$log_dir/macos-build.log"

mac_app="$mac_derived/Build/Products/Debug/OneReader.app"
test -d "$mac_app"
mac_entitlements="$(codesign -d --entitlements :- "$mac_app" 2>/dev/null)"
printf '%s\n' "$mac_entitlements" > "$log_dir/macos-entitlements.plist"
if ! grep -q "CloudKit" "$log_dir/macos-entitlements.plist" || ! grep -q "$container_id" "$log_dir/macos-entitlements.plist" || ! grep -q "<string>Development</string>" "$log_dir/macos-entitlements.plist"; then
  echo "Built macOS app is missing expected Development CloudKit entitlements for $container_id." >&2
  cat "$log_dir/macos-entitlements.plist" >&2
  exit 1
fi
echo "Verified macOS entitlements include CloudKit + $container_id (Development)."

echo "[2/5] Building CloudKit-signed OneReader-iOS + OneReader-iOSLayoutTests for physical iPhone..."
xcodebuild \
  -project "$repo_root/OneReader.xcodeproj" \
  -scheme OneReader-iOS \
  -configuration Debug \
  -destination "platform=iOS,id=$device_id" \
  -derivedDataPath "$ios_derived" \
  -skipMacroValidation \
  -onlyUsePackageVersionsFromResolvedFile \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$team_id" \
  CODE_SIGN_STYLE=Automatic \
  ONEREADER_IOS_BUNDLE_IDENTIFIER=io.github.zzqDeco.OneReader \
  ONEREADER_CAPTURE_APP_GROUP=group.io.github.zzqDeco.OneReader.capture \
  ONEREADER_IOS_DISPLAY_NAME=OneReader \
  ONEREADER_CLOUDKIT_ENABLED=YES \
  ONEREADER_CLOUDKIT_CONTAINER_ID="$container_id" \
  ONEREADER_IOS_ENTITLEMENTS=Resources/OneReader-iOS-CloudKit.entitlements \
  ONEREADER_LIVE_CLOUDKIT_RUN_ID="$run_id" \
  build-for-testing 2>&1 | tee "$log_dir/ios-build.log"

mac_seeded=0
cleanup_ephemeral_zone() {
  if [[ "$mac_seeded" == "1" ]]; then
    local cleanup_log="$log_dir/mac-cleanup.log"
    : > "$cleanup_log"
    open -W -n -g -j \
      -o "$cleanup_log" --stderr "$cleanup_log" \
      --env "ONEREADER_LIVE_CLOUDKIT_STAGE=mac-cleanup" \
      --env "ONEREADER_LIVE_CLOUDKIT_RUN_ID=$run_id" \
      "$mac_app" >/dev/null 2>&1 || true
  fi
}
trap cleanup_ephemeral_zone EXIT

echo "[3/5] Stage 1 (Mac): Seeding all 10 OR* record types + CKAsset to real iCloud..."
mac_seed_log="$log_dir/mac-seed.log"
: > "$mac_seed_log"
mac_seeded=1
open -W -n -g -j \
  -o "$mac_seed_log" --stderr "$mac_seed_log" \
  --env "ONEREADER_LIVE_CLOUDKIT_STAGE=mac-seed" \
  --env "ONEREADER_LIVE_CLOUDKIT_RUN_ID=$run_id" \
  "$mac_app"
cat "$mac_seed_log"
if ! grep -q "LIVE_CLOUDKIT_STAGE_OK stage=mac-seed runID=$run_id" "$mac_seed_log"; then
  echo "Mac seed stage failed." >&2
  exit 1
fi

echo "[4/5] Stage 2 (Physical iPhone): Pulling from iCloud, verifying SHA-256 content, mutating, and pushing back..."
xcodebuild \
  -project "$repo_root/OneReader.xcodeproj" \
  -scheme OneReader-iOS \
  -configuration Debug \
  -destination "platform=iOS,id=$device_id" \
  -derivedDataPath "$ios_derived" \
  -only-testing:OneReader-iOSLayoutTests/LiveCloudKitCrossDeviceTests \
  -skipMacroValidation \
  -onlyUsePackageVersionsFromResolvedFile \
  ONEREADER_LIVE_CLOUDKIT_RUN_ID="$run_id" \
  TEST_RUNNER_ONEREADER_LIVE_CLOUDKIT_RUN_ID="$run_id" \
  test-without-building 2>&1 | tee "$log_dir/ios-test.log"
if ! grep -q "ios-pull-mutate-push complete zone=OneReaderLiveAcceptance_$run_id" "$log_dir/ios-test.log"; then
  echo "iPhone pull/mutate/push stage did not complete (or was skipped)." >&2
  exit 1
fi

echo "[5/5] Stage 3 (Mac): Pulling iPhone mutations from iCloud, verifying convergence, and deleting ephemeral zone..."
mac_verify_log="$log_dir/mac-verify.log"
: > "$mac_verify_log"
open -W -n -g -j \
  -o "$mac_verify_log" --stderr "$mac_verify_log" \
  --env "ONEREADER_LIVE_CLOUDKIT_STAGE=mac-verify-and-cleanup" \
  --env "ONEREADER_LIVE_CLOUDKIT_RUN_ID=$run_id" \
  "$mac_app"
cat "$mac_verify_log"
if ! grep -q "LIVE_CLOUDKIT_STAGE_OK stage=mac-verify-and-cleanup runID=$run_id" "$mac_verify_log"; then
  echo "Mac verification stage failed." >&2
  exit 1
fi
mac_seeded=0

echo "=== Live Mac <-> iPhone CloudKit Sync Verification PASSED ($run_id) ==="
