---
title: Antigravity loads a repository's project skills
state: proposed
kind: end-state
---

# Antigravity loads a repository's project skills

- Antigravity (`agy`) started through the project's `agy` wrapper lists every skill the project's reconcile installed, each at its path in the Nix store.
- `.agents/skills/<name>` stays a link into the store; no skill is copied into the repository.
- The wrapper writes `<project-root>/.agents/skills.json` at each launch, with one absolute entry per skill: its `<store-path>/share/claude-skills` folder.
- It starts the real `agy` with `--add-dir` for each entry, since `agy` refuses an entry outside its workspace folders ([discovery report](../../../reports/2026-12-03-antigravity-skill-discovery.md)).
- The reconciler is unchanged.
- `<project-root>/.agents/` is a real directory.
- The file is listed in `<git-common-dir>/info/exclude`; no tracked file changes.
- A `skills.json` the project commits is left as it is.
- Claude Code, Codex and Cursor read the same `.agents/skills/<name>` links as before.
- A skill `agy` loads finds its `<skill>.preferences.md`.
- The work is the wrapper's alone and doesn't wait on the layer split of `agent-skills-nix-layers`.

The wrapper and the file make up for `agy`'s loader and are temporary: `agy-loads-store-skills-unaided` says how to tell when each can go.

## Check

In a repository whose dev shell installs skills, after a reconcile, with the wrapper first on `PATH`:
`agy --print` with the listing prompt of `antigravity-probe-workspace-walk` names a skill only the project installs, with the opening words of its description and its `/nix/store` path, `find .agents/skills -maxdepth 1 -type d -not -name skills` prints only the project's own folders, and `git status --porcelain` is empty.
