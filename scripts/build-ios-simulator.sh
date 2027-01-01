#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
configuration="${CONFIGURATION:-Debug}"
destination="${ONEREADER_IOS_DESTINATION:-generic/platform=iOS Simulator}"
derived_data="${ONEREADER_IOS_DERIVED_DATA_PATH:-$repo_root/.onereader/DerivedData-iOS}"

if [[ "${ONEREADER_SKIP_PREFLIGHT:-0}" != "1" ]]; then
  "$repo_root/scripts/check-xcode-project.sh"
  python3 "$repo_root/scripts/check-apple-platform-metadata.py"
fi

xcodebuild \
  -project "$repo_root/OneReader.xcodeproj" \
  -scheme OneReader-iOS \
  -configuration "$configuration" \
  -destination "$destination" \
  -derivedDataPath "$derived_data" \
  -skipMacroValidation \
  -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGNING_ALLOWED=NO \
  DEVELOPMENT_TEAM="" \
  ONEREADER_CLOUDKIT_ENABLED=NO \
  ONEREADER_IOS_ENTITLEMENTS=Resources/OneReader-iOS.entitlements \
  ARCHS=arm64 \
  build-for-testing

echo "Universal iPhone/iPad build-for-testing passed for $destination."

if [[ "${ONEREADER_SKIP_IOS_SIMULATOR_TESTS:-0}" == "1" ]]; then
  exit 0
fi

if [[ "$destination" != *"iOS Simulator"* ]]; then
  echo "Skipping Simulator test-without-building for non-Simulator destination ($destination)."
  exit 0
fi

test_destination=""
if [[ "$destination" != "generic/platform=iOS Simulator" ]]; then
  test_destination="$destination"
else
  sim_udid="$(python3 - <<'PY'
import json
import re
import subprocess

raw = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"], text=True)
data = json.loads(raw)
best = None
for runtime, devices in data.get("devices", {}).items():
    match = re.search(r"SimRuntime\.iOS-(\d+)-(\d+)", runtime)
    if not match:
        continue
    version = (int(match.group(1)), int(match.group(2)))
    if version < (26, 1):
        continue
    for device in devices:
        if not device.get("isAvailable", False):
            continue
        name = device.get("name", "")
        if "iPhone" not in name:
            continue
        candidate = (version, 1 if device.get("state") == "Booted" else 0, name, device["udid"])
        if best is None or candidate > best:
            best = candidate
if best:
    print(best[3])
PY
)"
  if [[ -n "$sim_udid" ]]; then
    test_destination="platform=iOS Simulator,id=$sim_udid"
  fi
fi

if [[ -n "$test_destination" ]]; then
  echo "Running OneReader-iOSLayoutTests on iOS Simulator ($test_destination)..."
  xcodebuild \
    -project "$repo_root/OneReader.xcodeproj" \
    -scheme OneReader-iOS \
    -configuration "$configuration" \
    -destination "$test_destination" \
    -derivedDataPath "$derived_data" \
    -skipMacroValidation \
    -onlyUsePackageVersionsFromResolvedFile \
    -only-testing:OneReader-iOSLayoutTests \
    CODE_SIGNING_ALLOWED=NO \
    DEVELOPMENT_TEAM="" \
    ONEREADER_CLOUDKIT_ENABLED=NO \
    ONEREADER_IOS_ENTITLEMENTS=Resources/OneReader-iOS.entitlements \
    ARCHS=arm64 \
    test-without-building
  echo "OneReader-iOSLayoutTests passed on iOS Simulator ($test_destination)."
else
  echo "No available iOS 26.1+ Simulator runtime installed locally; skipped test-without-building after verifying build-for-testing."
fi
