#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
: "${ONEREADER_IOS_DEVICE_ID:?Set ONEREADER_IOS_DEVICE_ID to a connected physical iOS/iPadOS device UDID}"
: "${ONEREADER_DEVELOPMENT_TEAM:?Set ONEREADER_DEVELOPMENT_TEAM to your paid Apple Developer Team ID}"

device_listing="$(xcrun devicectl list devices --columns UDID Identifier Fidelity Platform State 2>/dev/null || xcrun devicectl list devices --columns Identifier Reality Platform State)"
device_line="$(printf '%s\n' "$device_listing" | awk -v id="$ONEREADER_IOS_DEVICE_ID" 'index($0, id) > 0 && $0 !~ /unavailable/ && $0 ~ /(available|connected)/')"
if [[ -z "$device_line" || "$device_line" != *"physical"* || "$device_line" != *"iOS"* ]]; then
  echo "Refusing to run: $ONEREADER_IOS_DEVICE_ID is not a connected, available physical iOS/iPadOS device." >&2
  exit 1
fi

result_dir="${ONEREADER_IOS_TEST_RESULT_DIR:-$repo_root/.onereader/acceptance/ios-device/$(date -u +%Y%m%dT%H%M%SZ)}"
mkdir -p "$result_dir"

test_selection=(-only-testing:OneReader-iOSLayoutTests)
if [[ "${ONEREADER_IOS_SKIP_UI_TESTS:-0}" != "1" ]]; then
  test_selection+=(-only-testing:OneReader-iOSUITests)
fi

cloudkit_enabled="${ONEREADER_CLOUDKIT_ENABLED:-NO}"
if [[ "$cloudkit_enabled" == "YES" ]]; then
  default_ios_entitlements="Resources/OneReader-iOS-CloudKit.entitlements"
else
  default_ios_entitlements="Resources/OneReader-iOS.entitlements"
fi
ios_entitlements="${ONEREADER_IOS_ENTITLEMENTS:-$default_ios_entitlements}"

xcodebuild \
  -project "$repo_root/OneReader.xcodeproj" \
  -scheme OneReader-iOS \
  -configuration Debug \
  -destination "platform=iOS,id=$ONEREADER_IOS_DEVICE_ID" \
  -derivedDataPath "$repo_root/.onereader/DerivedData-iOS-Acceptance" \
  -resultBundlePath "$result_dir/device-tests.xcresult" \
  -collect-test-diagnostics never \
  "${test_selection[@]}" \
  -skipMacroValidation \
  -disableAutomaticPackageResolution \
  -onlyUsePackageVersionsFromResolvedFile \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$ONEREADER_DEVELOPMENT_TEAM" \
  CODE_SIGN_STYLE=Automatic \
  ONEREADER_CLOUDKIT_ENABLED="$cloudkit_enabled" \
  ONEREADER_IOS_ENTITLEMENTS="$ios_entitlements" \
  ONEREADER_IOS_PUBLIC_PDF_TEST="${ONEREADER_IOS_PUBLIC_PDF_TEST:-NO}" \
  ONEREADER_IOS_BUNDLE_IDENTIFIER="${ONEREADER_IOS_ACCEPTANCE_BUNDLE_ID:-io.github.zzqDeco.OneReader.Acceptance}" \
  ONEREADER_CAPTURE_APP_GROUP="${ONEREADER_ACCEPTANCE_APP_GROUP:-group.io.github.zzqDeco.OneReader.acceptance}" \
  'ONEREADER_IOS_DISPLAY_NAME=OneReader Acceptance' \
  test 2>&1 | tee "$result_dir/device-tests.log"
