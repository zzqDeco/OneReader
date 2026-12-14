# Branching and pull-request workflow

OneReader uses **trunk-based development** on `main` paired with **immutable
`release/vX.Y.Z` archive branches** (the former `dev` integration branch is
retired).

## Branch roles

- `main`: the single ongoing development and releasable trunk branch.
- `feat/*` (or `feature/*`): user-visible behavior.
- `fix/*`: defect repair.
- `docs/*`: documentation-only changes.
- `refactor/*`: internal structure without intended behavior change.
- `test/*`: verification harnesses.
- `ci/*`: GitHub Actions and packaging.
- `chore/*`: repository maintenance.
- `release/vX.Y.Z`: permanent, immutable release archive cut directly from an
  exact verified `main` commit. Never delete, force-push, or append commits to
  a published release branch or tag; fixes always land on `main` and cut a new
  semantic version.

## Standard flow

1. Start from a clean and current `main`.
2. Create one focused topic branch.
3. Add or update an implementation plan under `plan/` before non-trivial work.
4. Keep current-state documentation and source notes synchronized.
5. Run the local validation bundle (`scripts/validate-native.sh`).
6. Open a pull request targeting `main`.
7. Merge into `main` using `squash` or `rebase` (linear history) only after
   current-head review and required `CI / Native validation` are clean.
8. When cutting a release (after version metadata in `project.yml` /
   `Resources/Info*.plist` / `Resources/ReleaseMetadata.plist` and native
   acceptance have landed on `main`), push a new immutable archive branch from
   the exact verified `main` tip:

   ```bash
   git push origin main:refs/heads/release/vX.Y.Z
   ```

9. `.github/workflows/release.yml` validates the new archive branch against
   `origin/main` and `Resources/Info.plist`, reruns `scripts/validate-native.sh`,
   packages the DMG/ZIP/manifest/SHA-256 bundle, creates the permanent annotated
   `vX.Y.Z` tag, and publishes the GitHub Release.

Direct routine pushes to `main` are blocked by repository protection. `main`
requires pull requests, linear history (`squash` / `rebase`), and a strict
`CI / Native validation` check from GitHub Actions, enforces the policy for
administrators, and rejects force pushes and deletion. Published `release/v*`
branches and `v*` tags are protected against modification, force pushes, and
deletion.

## Commit format

Use Conventional Commits:

```text
feat(reader): add PDF comparison mode
fix(github): reject stale raw-content responses
docs(architecture): record snapshot invalidation
```

## Validation boundaries

Green CI proves deterministic build and tests. It does not prove native visual
acceptance, live GitHub reachability, PDF fidelity, signing, or notarization.
Those gates remain separately recorded.
