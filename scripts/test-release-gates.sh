#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$repo_root/Resources/Info.plist")"
valid_branch="release/v${version}"
valid_tag="v${version}"

fixture="$(mktemp -d "${TMPDIR:-/tmp}/OneReaderReleaseGate.XXXXXX")"
trap 'find "$fixture" -depth -delete 2>/dev/null || true' EXIT

git -C "$fixture" init --quiet
git -C "$fixture" config user.name "OneReader Release Test"
git -C "$fixture" config user.email "noreply@onereader.local"
mkdir -p "$fixture/Resources"
cp "$repo_root/Resources/Info.plist" "$fixture/Resources/Info.plist"
git -C "$fixture" add Resources/Info.plist
git -C "$fixture" commit --quiet -m "fixture"
commit="$(git -C "$fixture" rev-parse HEAD)"
git -C "$fixture" update-ref refs/remotes/origin/main "$commit"
git -C "$fixture" checkout --quiet -b "$valid_branch"

# 1. Valid newly created release/vX.Y.Z branch at exact origin/main tip passes.
RELEASE_REPO_ROOT="$fixture" \
  RELEASE_BRANCH="$valid_branch" \
  RELEASE_EVENT_CREATED="true" \
  RELEASE_EVENT_FORCED="false" \
  "$repo_root/scripts/validate-release-ref.sh" >/dev/null

# 2. Non-canonical or missing-v branch names must be rejected.
for bad_branch in "release/${version}" "release/v0${version}" "release/preview"; do
  if RELEASE_REPO_ROOT="$fixture" \
    RELEASE_BRANCH="$bad_branch" \
    RELEASE_EVENT_CREATED="true" \
    RELEASE_EVENT_FORCED="false" \
    "$repo_root/scripts/validate-release-ref.sh" >/dev/null 2>&1; then
    echo "Invalid release branch name ($bad_branch) must be rejected." >&2
    exit 1
  fi
done

# 3. Updating or force-pushing an existing release archive must be rejected.
if RELEASE_REPO_ROOT="$fixture" \
  RELEASE_BRANCH="$valid_branch" \
  RELEASE_EVENT_CREATED="false" \
  RELEASE_EVENT_FORCED="false" \
  "$repo_root/scripts/validate-release-ref.sh" >/dev/null 2>&1; then
  echo "Appending to a published release branch must be rejected." >&2
  exit 1
fi
if RELEASE_REPO_ROOT="$fixture" \
  RELEASE_BRANCH="$valid_branch" \
  RELEASE_EVENT_CREATED="true" \
  RELEASE_EVENT_FORCED="true" \
  "$repo_root/scripts/validate-release-ref.sh" >/dev/null 2>&1; then
  echo "Force-pushing a release branch must be rejected." >&2
  exit 1
fi

# 4. Version mismatch with Info.plist must be rejected.
if RELEASE_REPO_ROOT="$fixture" \
  RELEASE_BRANCH="release/v99.99.99" \
  RELEASE_EVENT_CREATED="true" \
  RELEASE_EVENT_FORCED="false" \
  "$repo_root/scripts/validate-release-ref.sh" >/dev/null 2>&1; then
  echo "A release branch mismatching Info.plist version must be rejected." >&2
  exit 1
fi

# 5. Re-releasing a version whose tag already exists must be rejected.
git -C "$fixture" tag -a "$valid_tag" -m "existing release" "$commit"
if RELEASE_REPO_ROOT="$fixture" \
  RELEASE_BRANCH="$valid_branch" \
  RELEASE_EVENT_CREATED="true" \
  RELEASE_EVENT_FORCED="false" \
  "$repo_root/scripts/validate-release-ref.sh" >/dev/null 2>&1; then
  echo "An existing release tag must be rejected." >&2
  exit 1
fi
git -C "$fixture" tag -d "$valid_tag" >/dev/null

# 6. A release branch behind origin/main tip must be rejected.
git -C "$fixture" checkout --quiet --detach "$commit"
git -C "$fixture" commit --quiet --allow-empty -m "new main tip"
git -C "$fixture" update-ref refs/remotes/origin/main HEAD
git -C "$fixture" checkout --quiet "$valid_branch"
if RELEASE_REPO_ROOT="$fixture" \
  RELEASE_BRANCH="$valid_branch" \
  RELEASE_EVENT_CREATED="true" \
  RELEASE_EVENT_FORCED="false" \
  "$repo_root/scripts/validate-release-ref.sh" >/dev/null 2>&1; then
  echo "A release branch behind origin/main tip must be rejected." >&2
  exit 1
fi

echo "Release gate tests passed."
