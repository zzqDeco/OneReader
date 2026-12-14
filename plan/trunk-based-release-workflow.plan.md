# Trunk-Based Main & Immutable Release Archive Workflow Plan

Status: Delivered — PR #39 squash-merged to `main` (`ab559d5`), `origin/dev` retired, linear history & `release/v*` rulesets active.

## Goal

Retire the `dev` integration branch and adopt a single-trunk `main` workflow
with linear-history PR merges (`squash` / `rebase`) and immutable
`release/vX.Y.Z` archive branches that drive `.github/workflows/release.yml`,
aligned with the `teamie` branching model.

## Scope

1. **Workflows & release gates**:
   - Narrow `.github/workflows/ci.yml` to `main` (`push` & `pull_request`).
   - Switch `.github/workflows/release.yml` to trigger on pushing a new
     `release/v*` archive branch from verified `main` (plus dry-run
     `workflow_dispatch`), creating the permanent annotated `vX.Y.Z` tag and
     GitHub Release after native validation and checksum verification.
   - Update `scripts/validate-release-ref.sh` and `scripts/test-release-gates.sh`
     to validate canonical SemVer `release/vX.Y.Z` branches, reject updates/force
     pushes, enforce exact `origin/main` tip match, reject pre-existing tags,
     and verify `Resources/Info.plist` version alignment.
2. **Documentation**:
   - Update `AGENTS.md`, `doc/branching.md`, `doc/github-actions.md`, `README.md`,
     and `plan/README.md`.
3. **GitHub remote governance** (applied with PR merge):
   - Configure `main` for linear history (`required_linear_history: true`,
     `allow_merge_commit: false`, `allow_squash_merge: true`,
     `allow_rebase_merge: true`) while preserving strict `Native validation` and
     admin enforcement.
   - Remove `dev` branch protection and delete remote `origin/dev` (already
     fully merged into `main` at `dce6444`).
   - Add `release/v*` immutability and creation rulesets and allow GitHub
     Actions release publication to create `v*` tags while keeping published
     tags immutable.

## Verification

- `scripts/test-release-gates.sh`
- `python3 scripts/check-doc-index.py`
- `scripts/validate-native.sh && git diff --check`
- Hosted PR `CI / Native validation` + post-merge `main` push CI
- Verify live GitHub repo settings, branch list (`dev` absent), `main`
  protection, and active rulesets via `gh api`.
