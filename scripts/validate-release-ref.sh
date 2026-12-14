#!/usr/bin/env bash
set -euo pipefail

repo_root="${RELEASE_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
branch="${RELEASE_BRANCH:-${GITHUB_REF_NAME:-}}"
created="${RELEASE_EVENT_CREATED:-true}"
forced="${RELEASE_EVENT_FORCED:-false}"
remote_main_ref="${REMOTE_MAIN_REF:-refs/remotes/origin/main}"

if [[ "$created" != "true" || "$forced" != "false" ]]; then
  echo "Published release branches are permanent archives; cut a new version from main." >&2
  exit 1
fi

if [[ ! "$branch" =~ ^release/v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  echo "Release branch must match release/vX.Y.Z with canonical SemVer numbers." >&2
  exit 1
fi

tag="${branch#release/}"
version="${tag#v}"

head_commit="$(git -C "$repo_root" rev-parse HEAD)"
main_commit="$(git -C "$repo_root" rev-parse "$remote_main_ref")"
if [[ "$head_commit" != "$main_commit" ]]; then
  echo "Release branch checkout ($head_commit) must exactly match origin/main tip ($main_commit)." >&2
  exit 1
fi

for candidate_ref in "refs/heads/$branch" "refs/remotes/origin/$branch"; do
  if git -C "$repo_root" rev-parse --verify --quiet "$candidate_ref" >/dev/null; then
    branch_commit="$(git -C "$repo_root" rev-parse "$candidate_ref")"
    if [[ "$branch_commit" != "$head_commit" ]]; then
      echo "Release branch ref $candidate_ref ($branch_commit) must match checked-out commit ($head_commit)." >&2
      exit 1
    fi
  fi
done

if git -C "$repo_root" rev-parse --verify --quiet "refs/tags/$tag" >/dev/null; then
  echo "Release tag $tag already exists and must never be rewritten." >&2
  exit 1
fi

actual="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$repo_root/Resources/Info.plist")"
if [[ "$actual" != "$version" ]]; then
  echo "Info.plist version $actual does not match release branch $branch." >&2
  exit 1
fi

echo "Release branch validation passed for $branch ($tag) at $head_commit."
