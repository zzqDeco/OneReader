#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
platform="${1:-ios}"
: "${ONEREADER_DEVELOPMENT_TEAM:?Set ONEREADER_DEVELOPMENT_TEAM to your paid Apple Developer Team ID}"

output_root="${ONEREADER_APPSTORE_OUTPUT_DIR:-$repo_root/dist/appstore-$platform}"
mkdir -p "$output_root"
staging_dir="$(mktemp -d "${TMPDIR:-/tmp}/OneReaderAppStoreExport.XXXXXX")"
trap 'rm -rf "$staging_dir"' EXIT

export_options="$staging_dir/ExportOptions.plist"
ONEREADER_DEVELOPMENT_TEAM="$ONEREADER_DEVELOPMENT_TEAM" \
python3 - "$repo_root/Config/ExportOptions-AppStore.plist" "$export_options" <<'PY'
import os
import plistlib
import sys
from pathlib import Path

source = Path(sys.argv[1])
dest = Path(sys.argv[2])
data = plistlib.loads(source.read_bytes())

def expand(value):
    if isinstance(value, str):
        value = value.replace("$(ONEREADER_DEVELOPMENT_TEAM)", os.environ["ONEREADER_DEVELOPMENT_TEAM"])
        if "$(" in value:
            raise SystemExit(f"Unexpanded variable in ExportOptions: {value!r}")
        return value
    if isinstance(value, list):
        return [expand(item) for item in value]
    if isinstance(value, dict):
        return {k: expand(v) for k, v in value.items()}
    return value

dest.write_bytes(plistlib.dumps(expand(data), fmt=plistlib.FMT_XML, sort_keys=True))
PY

case "$platform" in
  ios)
    scheme="OneReader-iOS"
    destination="generic/platform=iOS"
    archive_path="$output_root/OneReader-iOS.xcarchive"
    # Under CODE_SIGN_STYLE=Automatic, `archive` signs with the Development profile and
    # `-exportArchive` (method=app-store-connect) automatically re-signs and promotes
    # `aps-environment` and CloudKit environment to Production.
    extra_settings=(
      "ONEREADER_CLOUDKIT_ENABLED=${ONEREADER_CLOUDKIT_ENABLED:-YES}"
      "ONEREADER_IOS_ENTITLEMENTS=${ONEREADER_IOS_ENTITLEMENTS:-Resources/OneReader-iOS-CloudKit.entitlements}"
    )
    ;;
  macos)
    scheme="OneReader-macOS"
    destination="generic/platform=macOS"
    archive_path="$output_root/OneReader-macOS.xcarchive"
    extra_settings=(
      "ONEREADER_MACOS_ENTITLEMENTS=${ONEREADER_MACOS_ENTITLEMENTS:-Resources/OneReader-CloudKit.entitlements}"
    )
    ;;
  *)
    echo "Usage: scripts/export-appstore.sh [ios|macos]" >&2
    exit 1
    ;;
esac

rm -rf "$archive_path" "$output_root/export"

xcodebuild \
  -project "$repo_root/OneReader.xcodeproj" \
  -scheme "$scheme" \
  -configuration Release \
  -destination "$destination" \
  -archivePath "$archive_path" \
  -skipMacroValidation \
  -onlyUsePackageVersionsFromResolvedFile \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$ONEREADER_DEVELOPMENT_TEAM" \
  CODE_SIGN_STYLE=Automatic \
  "${extra_settings[@]}" \
  archive

xcodebuild \
  -exportArchive \
  -archivePath "$archive_path" \
  -exportPath "$output_root/export" \
  -exportOptionsPlist "$export_options" \
  -allowProvisioningUpdates

echo "Exported $platform App Store / TestFlight package to $output_root/export"
