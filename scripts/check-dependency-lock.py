#!/usr/bin/env python3
from __future__ import annotations

import json
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
LOCK_PATH = ROOT / "Package.resolved"
EXPECTED_PINS = {
    "grdb.swift": "7.10.0",
    "zipfoundation": "0.9.20",
    "swiftsoup": "2.13.9",
    "swift-markdown": "0.8.0",
    "swift-cmark": "0.8.0",
}


def main() -> int:
    payload = json.loads(LOCK_PATH.read_text(encoding="utf-8"))
    pins = payload.get("pins", [])
    by_identity = {pin["identity"]: pin for pin in pins}
    errors: list[str] = []

    for identity, version in EXPECTED_PINS.items():
        pin = by_identity.get(identity)
        actual = pin and pin.get("state", {}).get("version")
        if actual != version:
            errors.append(f"{identity}: expected {version}, found {actual}")

    unexpected = sorted(set(by_identity) - set(EXPECTED_PINS))
    if unexpected:
        errors.append(f"unexpected resolved package pins: {', '.join(unexpected)}")

    if errors:
        for error in errors:
            print(error, file=sys.stderr)
        return 1

    print(f"dependency lock validation passed ({len(pins)} pins)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
