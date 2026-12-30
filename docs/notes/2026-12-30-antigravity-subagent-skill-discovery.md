---
title: Antigravity 1.6.5 subagent and worktree project-skill discovery
state: current
as-of: "agy 1.6.5"
---

# Antigravity 1.6.5 subagent and worktree project-skill discovery

## Findings

Live subagent discovery probes on `agy 1.6.5` (covering both `self` and `research` subagents inside an isolated workspace) establish two changes since the `agy 1.5.22` report (`2026-12-03-antigravity-skill-discovery.md`) and three compounding failure modes in the `--add-dir` + `.agents/skills.json` workaround.

| Case | Workspace `.agents/` entry | Target vs `Active Workspaces` | Loaded (`self`) | Loaded (`research`) |
| --- | --- | --- | --- | --- |
| 1 | `.agents/skills/<name>/SKILL.md` (real dir + real file) | Inside workspace | yes | yes |
| 2 | `.agents/skills/<name>/SKILL.md` (real dir + file symlink) | Outside `Active Workspaces` (`/nix/store/...`) | no | no |
| 3 | `.agents/skills/<name>/SKILL.md` (real dir + file symlink) | Inside `Active Workspaces` | yes | yes (when inherited) |
| 4 | `.agents/skills/<name>` (directory symlink) | Inside `Active Workspaces` | yes | yes (when inherited) |
| 5 | `.agents/skills/<name>` (directory symlink) | Outside `Active Workspaces` (`/nix/store/...`) | no | no |
| 6 | `.agents/skills.json` absolute path | Inside `Active Workspaces` | yes | yes (when inherited) |
| 7 | `.agents/skills.json` absolute path | Outside `Active Workspaces` (`/nix/store/...`) | no | no |
| 8 | `.agents/skills.json` relative dir holding real skill dir | Inside workspace | yes | yes |
| 9 | `.agents/skills.json` relative dir holding directory symlink | Outside `Active Workspaces` | no | no |

- **Symlinks inside `Active Workspaces` now load in `agy 1.6.1+`:** unlike `agy 1.5.22`, `agy 1.6.5` follows directory and file symlinks under `.agents/skills/` whenever the resolved realpath lies inside an `Active Workspaces` root.
- **Workspace confinement remains strict for `/nix/store`:** every workspace symlink and `.agents/skills.json` entry whose resolved target lies outside `Active Workspaces` is silently skipped in both top-level and subagent sessions.
- **Subagents honor project-scoped discovery natively:** both `self` and `research` subagents load workspace-confined real directories under `.agents/skills/` (and workspace-confined symlinks or `skills.json` entries) without manual `Active Workspaces` overrides.

## Why per-skill `--add-dir` breaks in long-lived sessions and worktrees

- **Store-hash drift across catalog rebuilds:** passing `--add-dir /nix/store/<hash>-agent-skill-<name>/share/agent-skills` at launch pins a session's `Active Workspaces` to the store hashes present at start (and accumulates stale or garbage-collected hashes across resumes), so the next catalog update advances `.agents/skills/*` and `.agents/skills.json` outside the running session's `Active Workspaces`.
- **Branch-workspace subagent cloning:** spawning a `Workspace: "branch"` subagent clones every existing `Active Workspaces` directory into a temporary worktree directory, replacing the `/nix/store/...` paths inherited by child subagents and breaking containment.
- **Unreconciled fresh linked worktrees:** `git worktree add` checks out tracked `.agents/skills.yaml` and `.agents/skills/*.preferences.md` without running interactive `direnv`, leaving `.agents/skills/` empty until either a `post-checkout` hook or `direnv` reconciles it.

## Resolution

- `agent-skills-catalog-reconcile` adds `--mode copy` (`AGENT_SKILLS_INSTALL_MODE=copy` and Home Manager `programs.agent-skills-nix.catalog.installMode = "copy"`), which atomically materializes owner-writable, workspace-confined skill directories tagged with `.agent-skills-catalog-managed.json` while keeping unmanaged project directories and `*.preferences.md` untouched.
- `--hm-catalog <path>` (`AGENT_SKILLS_HM_CATALOG`) supplies the Tier-1 Nix-store catalog path directly (still enforcing manifest URL and revision matching) so sandboxed `git` `post-checkout` hooks can reconcile fresh linked worktrees offline even when `$XDG_DATA_HOME` is outside the sandbox read allowlist.
