---
state: proposed
needs:
  - agy-wrapper-in-dev-shell
  - skills-json-exclude-handling
  - antigravity-skills-json-tests
  - antigravity-preferences-lookup
  - antigravity-docs
  - agy-loads-store-skills-unaided
---

# Antigravity loads a repository's project skills

Make Antigravity (`agy`) load a repository's Nix-store project skills without copying them into the checkout, through a temporary `agy` wrapper and `.agents/skills.json`.
Keep the reconciler unchanged and track a repeatable release probe so the wrapper and generated manifest can be retired once `agy` loads store skills unaided.

| Before | After |
| --- | --- |
| `agy` silently skips `.agents/skills/<name>` store symlinks in project checkouts | The `agy` wrapper writes `.agents/skills.json` and passes `--add-dir` per skill store folder |
| Loading project skills in `agy` requires copying files into the working tree | `.agents/skills/<name>` stays a Nix-store symlink and `git status` stays clean via `info/exclude` |
| No repeatable test tracks when `agy` drops this loader restriction | A release probe defines exact criteria to remove `--add-dir` and retire the wrapper |

**Scope:** CLI interaction · Targets `nhooey/agent-skills-nix` `agy` wrapper and dev-shell integration · Constraint: reconciler stays unchanged, no skill files are copied into checkouts, and git-tracked `skills.json` files stay untouched.

## Desired state

- Antigravity (`agy`) started through the project's `agy` wrapper lists every skill the project's reconcile installed, each at its path in the Nix store.
- `.agents/skills/<name>` stays a link into the store; no skill is copied into the repository.
- The wrapper writes `<project-root>/.agents/skills.json` at each launch, with one absolute entry per skill: its `<store-path>/share/claude-skills` folder.
- It starts the real `agy` with `--add-dir` for each entry, since `agy` refuses an entry outside its workspace folders ([discovery report](../../docs/notes/2026-12-03-antigravity-skill-discovery.md)).
- The reconciler is unchanged.
- `<project-root>/.agents/` is a real directory.
- The file is listed in `<git-common-dir>/info/exclude`; no tracked file changes.
- A `skills.json` the project commits is left as it is.
- Claude Code, Codex, and Cursor read the same `.agents/skills/<name>` links as before.
- A skill `agy` loads finds its `<skill>.preferences.md`.
- The wrapper and the file make up for `agy`'s loader and are temporary: `agy-loads-store-skills-unaided` says how to tell when each can go.

### Check

- In a repository whose dev shell installs skills, after a reconcile with the wrapper first on `PATH`, `agy --print` names a skill only the project installs with the opening words of its description and its `/nix/store` path.
- `find .agents/skills -maxdepth 1 -type d -not -name skills` prints only the project's own folders, and `git status --porcelain` is empty.

## Scope boundaries

### Non-Goals

- **Layer split of `lib/` and `tests/`:** owned by [agent-skills-nix layers](../agent-skills-nix-layers/_0-overview.md); this wrapper does not wait on that split.
- **Reconciler or non-Antigravity harness changes:** Claude Code, Codex, and Cursor continue reading `.agents/skills/<name>` links unchanged.
- **Editor or non-wrapper `agy` launchers:** the wrapper applies only when `agy` is started through it on `PATH`.

### Rabbit Holes

> [!WARNING]
>
> Do not pass `--add-dir /nix/store` as a shortcut; add only each installed skill's store directory so unrelated store paths do not enter the agent workspace.
> Do not copy skills into `.agents/skills/` or modify a git-tracked `.agents/skills.json`.

## Architecture and domains

```mermaid
flowchart LR
  Links[".agents/skills/* links"] --> Wrapper["agy wrapper"]
  Wrapper --> Manifest[".agents/skills.json"]
  Wrapper --> Exclude["git info/exclude"]
  Wrapper -->|"--add-dir per skill"| RealAgy["real agy"]
```

| Domain | Owns | Directory |
| --- | --- | --- |
| Wrapper | `agy` wrapper package, dev-shell integration, `info/exclude` handling, and bats tests | [`wrapper/`](wrapper/) |
| Verification | Preferences lookup verification, documentation, and the release probe that determines when the wrapper can be retired | [`verification/`](verification/) |

- **Discovery findings and evidence:** [Antigravity CLI skill discovery](../../docs/notes/2026-12-03-antigravity-skill-discovery.md)
