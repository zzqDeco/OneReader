#!/usr/bin/env python3

from __future__ import annotations

import json
import plistlib
import re
import struct
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
BUNDLE_ID = "io.github.zzqDeco.OneReader"


def load_project_versions(project_text: str) -> tuple[str, str]:
    version_match = re.search(
        r'^\s*MARKETING_VERSION:\s*(?:&\S+\s+)?"?([^"\s#]+)"?',
        project_text,
        re.MULTILINE,
    )
    build_match = re.search(
        r'^\s*CURRENT_PROJECT_VERSION:\s*(?:&\S+\s+)?"?([^"\s#]+)"?',
        project_text,
        re.MULTILINE,
    )
    if not version_match or not build_match:
        raise ValueError("project.yml is missing MARKETING_VERSION or CURRENT_PROJECT_VERSION")
    return version_match.group(1), build_match.group(1)


def png_size(path: Path) -> tuple[int, int]:
    payload = path.read_bytes()[:24]
    if len(payload) != 24 or payload[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path.relative_to(ROOT)} is not a valid PNG")
    return struct.unpack(">II", payload[16:24])


def add_equal(errors: list[str], label: str, actual: object, expected: object) -> None:
    if actual != expected:
        errors.append(f"{label}: expected {expected!r}, found {actual!r}")


def main() -> int:
    errors: list[str] = []
    project = (ROOT / "project.yml").read_text(encoding="utf-8")
    try:
        version, build = load_project_versions(project)
    except ValueError as error:
        print(error, file=sys.stderr)
        return 1
    mac_info = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    ios_info = plistlib.loads((ROOT / "Resources/Info-iOS.plist").read_bytes())
    share_info = plistlib.loads((ROOT / "Resources/Info-Share.plist").read_bytes())

    for label, payload in (("macOS Info", mac_info), ("iOS Info", ios_info)):
        expected_id = "$(PRODUCT_BUNDLE_IDENTIFIER)" if label == "iOS Info" else BUNDLE_ID
        add_equal(errors, f"{label} bundle id", payload.get("CFBundleIdentifier"), expected_id)
        add_equal(
            errors,
            f"{label} marketing version",
            payload.get("CFBundleShortVersionString"),
            version,
        )
        add_equal(errors, f"{label} build", payload.get("CFBundleVersion"), build)
        add_equal(errors, f"{label} executable", payload.get("CFBundleExecutable"), "OneReader")

    add_equal(errors, "Share Info bundle id", share_info.get("CFBundleIdentifier"), "$(PRODUCT_BUNDLE_IDENTIFIER)")
    add_equal(errors, "Share Info marketing version", share_info.get("CFBundleShortVersionString"), version)
    add_equal(errors, "Share Info build", share_info.get("CFBundleVersion"), build)
    add_equal(errors, "Share Info package type", share_info.get("CFBundlePackageType"), "XPC!")
    if not isinstance(share_info.get("NSExtension"), dict):
        errors.append("Share Info NSExtension dictionary is missing")

    add_equal(errors, "macOS minimum version", mac_info.get("LSMinimumSystemVersion"), "26.1")
    add_equal(errors, "macOS icon", mac_info.get("CFBundleIconFile"), "AppIcon")
    add_equal(errors, "macOS icon name", mac_info.get("CFBundleIconName"), "AppIcon")
    add_equal(errors, "macOS export encryption compliance", mac_info.get("ITSAppUsesNonExemptEncryption"), False)
    add_equal(errors, "macOS app category", mac_info.get("LSApplicationCategoryType"), "public.app-category.productivity")
    add_equal(errors, "iOS export encryption compliance", ios_info.get("ITSAppUsesNonExemptEncryption"), False)
    add_equal(errors, "iOS app category", ios_info.get("LSApplicationCategoryType"), "public.app-category.productivity")
    add_equal(errors, "iOS device requirement", ios_info.get("LSRequiresIPhoneOS"), True)
    add_equal(
        errors,
        "iOS open-in-place",
        ios_info.get("LSSupportsOpeningDocumentsInPlace"),
        True,
    )
    if not ios_info.get("UISupportedInterfaceOrientations~ipad"):
        errors.append("iPad orientations are missing")

    package = (ROOT / "Package.swift").read_text(encoding="utf-8")
    base_xcconfig_path = ROOT / "Config/Base.xcconfig"
    if not base_xcconfig_path.is_file():
        errors.append("Config/Base.xcconfig is missing")
        base_xcconfig = ""
    else:
        base_xcconfig = base_xcconfig_path.read_text(encoding="utf-8")
    for expected in (
        f"ONEREADER_IOS_BUNDLE_IDENTIFIER = {BUNDLE_ID}",
        "ONEREADER_IOS_DISPLAY_NAME = OneReader",
        "ONEREADER_CLOUDKIT_CONTAINER_ID = iCloud.io.github.zzqDeco.OneReader",
        "ONEREADER_CAPTURE_APP_GROUP = group.io.github.zzqDeco.OneReader.capture",
        '#include? "Local.xcconfig"',
    ):
        if expected not in base_xcconfig:
            errors.append(f"Config/Base.xcconfig is missing default setting {expected}")
    for expected in (
        "Debug: Config/Base.xcconfig",
        "Release: Config/Base.xcconfig",
        "PRODUCT_BUNDLE_IDENTIFIER: $(ONEREADER_IOS_BUNDLE_IDENTIFIER)",
    ):
        if expected not in project:
            errors.append(f"project.yml is missing default identity setting {expected}")
    privacy_path = ROOT / "Resources/PrivacyInfo.xcprivacy"
    if not privacy_path.is_file():
        errors.append("Resources/PrivacyInfo.xcprivacy is missing")
    else:
        privacy = plistlib.loads(privacy_path.read_bytes())
        add_equal(errors, "PrivacyInfo NSPrivacyTracking", privacy.get("NSPrivacyTracking"), False)
        api_types = privacy.get("NSPrivacyAccessedAPITypes", [])
        reasons_by_category = {
            entry.get("NSPrivacyAccessedAPIType"): set(entry.get("NSPrivacyAccessedAPITypeReasons", []))
            for entry in api_types
            if isinstance(entry, dict)
        }
        for category, reason in (
            ("NSPrivacyAccessedAPICategoryDiskSpace", "E174.1"),
            ("NSPrivacyAccessedAPICategoryFileTimestamp", "C617.1"),
            ("NSPrivacyAccessedAPICategoryUserDefaults", "CA92.1"),
        ):
            if reason not in reasons_by_category.get(category, set()):
                errors.append(f"PrivacyInfo.xcprivacy missing {category} reason {reason}")
    if project.count("Resources/PrivacyInfo.xcprivacy") < 3:
        errors.append("project.yml must bundle Resources/PrivacyInfo.xcprivacy into macOS, iOS, and Share targets")
    add_equal(errors, "iOS Documents sharing", ios_info.get("UIFileSharingEnabled"), True)
    add_equal(errors, "iPhone ProMotion opt-in", ios_info.get("CADisableMinimumFrameDurationOnPhone"), True)
    for expected in (
        '.macOS("26.1")',
        '.iOS("26.1")',
        '.library(name: "OneReader"',
        '.executable(name: "OneReaderApp"',
    ):
        if expected not in package:
            errors.append(f"Package.swift is missing {expected}")
    for expected in (
        "OneReader-macOS:",
        "OneReader-iOS:",
        'TARGETED_DEVICE_FAMILY: "1,2"',
        "SUPPORTS_MACCATALYST: false",
    ):
        if expected not in project:
            errors.append(f"project.yml is missing {expected}")

    master = ROOT / "Design/AppIcon/OneReader-AppIcon-1024.png"
    try:
        add_equal(errors, "icon master dimensions", png_size(master), (1024, 1024))
    except (OSError, ValueError) as error:
        errors.append(str(error))

    catalog = ROOT / "Resources/Assets.xcassets/AppIcon.appiconset"
    contents = json.loads((catalog / "Contents.json").read_text(encoding="utf-8"))
    images = contents.get("images", [])
    expected_idioms = {"mac", "iphone", "ipad", "ios-marketing"}
    actual_idioms = {image.get("idiom") for image in images}
    if actual_idioms != expected_idioms:
        errors.append(
            f"AppIcon idioms: expected {sorted(expected_idioms)}, found {sorted(actual_idioms)}"
        )
    for image in images:
        filename = image.get("filename")
        size = image.get("size", "0x0").split("x", 1)[0]
        scale = image.get("scale", "0x").removesuffix("x")
        if not filename:
            errors.append(f"AppIcon entry has no filename: {image}")
            continue
        path = catalog / filename
        try:
            pixels = round(float(size) * float(scale))
            add_equal(errors, f"{filename} dimensions", png_size(path), (pixels, pixels))
        except (OSError, ValueError) as error:
            errors.append(str(error))
    if not (ROOT / "Resources/AppIcon.icns").is_file():
        errors.append("Resources/AppIcon.icns is missing")

    for script in (
        "generate-app-icons.sh",
        "generate-xcode-project.sh",
        "check-xcode-project.sh",
        "build-ios-simulator.sh",
    ):
        if not (ROOT / "scripts" / script).is_file():
            errors.append(f"scripts/{script} is missing")

    if errors:
        for error in errors:
            print(error, file=sys.stderr)
        return 1
    print(f"Apple platform metadata validation passed ({len(images)} icon slots).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
