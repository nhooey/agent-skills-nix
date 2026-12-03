---
state: proposed
observed-commit: c8d68dc
needs:
  - agy-wrapper-in-dev-shell
  - skills-json-exclude-handling
  - antigravity-skills-json-tests
  - antigravity-preferences-lookup
  - antigravity-docs
  - agy-loads-store-skills-unaided
---

# Antigravity loads a repository's project skills

## Observed state

PR #88 (`710edb4`) landed `packages.agy` (`scripts/agy.bash`, `scripts/default.nix`), which writes `<project-root>/.agents/skills.json` atomically from `.agents/skills/*` symlinks, adds `/.agents/skills.json` to `<git-common-dir>/info/exclude`, and execs the next `agy` on `PATH` with `--add-dir` for each skill's store folder, along with `tests/checks/agy-wrapper.bats` and initial `README.md` documentation.
PR #90 (`abe2aa7`) extended `scripts/agy.bash` to delegate through `nix-devshell-cached-exports --exec` when available on `PATH`.
Remaining work includes wiring `packages.agy` into the dev-shell module and hook by default, verifying preferences lookup through the wrapper, finishing documentation, and tracking the probe for retiring the wrapper.

## Desired state

- Antigravity (`agy`) started through the project's `agy` wrapper lists every skill the project's reconcile installed, each at its path in the Nix store.
- `.agents/skills/<name>` stays a link into the store; no skill is copied into the repository.
- The wrapper writes `<project-root>/.agents/skills.json` at each launch, with one absolute entry per skill: its `<store-path>/share/claude-skills` folder.
- It starts the real `agy` with `--add-dir` for each entry, since `agy` refuses an entry outside its workspace folders ([discovery report](../../reports/2026-12-03-antigravity-skill-discovery.md)).
- The reconciler is unchanged.
- `<project-root>/.agents/` is a real directory.
- The file is listed in `<git-common-dir>/info/exclude`; no tracked file changes.
- A `skills.json` the project commits is left as it is.
- Claude Code, Codex, and Cursor read the same `.agents/skills/<name>` links as before.
- A skill `agy` loads finds its `<skill>.preferences.md`.
- The work is the wrapper's alone and does not wait on the layer split of `agent-skills-nix-layers`.

The wrapper and the file make up for `agy`'s loader and are temporary: `agy-loads-store-skills-unaided` says how to tell when each can go.

### Verification invariants

In a repository whose dev shell installs skills, after a reconcile, with the wrapper first on `PATH`, `agy --print` names a skill only the project installs with the opening words of its description and its `/nix/store` path, `find .agents/skills -maxdepth 1 -type d -not -name skills` prints only the project's own folders, and `git status --porcelain` is empty.
