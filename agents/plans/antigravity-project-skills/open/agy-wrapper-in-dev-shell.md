---
title: The agy wrapper writes skills.json at launch and adds each skill's store folder
state: proposed
kind: implementation
part-of: antigravity-loads-project-skills
needs: [antigravity-skill-discovery-report]
touches: [scripts/agy.bash, scripts/default.nix, flake.nix, lib/devshell-skills-flake-module.nix, lib/devshell-skills-hook.nix, tests/checks/agy-wrapper.bats, checks.nix]
---

# The agy wrapper writes skills.json at launch and adds each skill's store folder

`agy` accepts an absolute `skills.json` entry only when it lies inside a workspace folder, and `--add-dir <folder>` makes a folder one.
A wrapper named `agy`, the package `packages.agy`, writes the file and adds the flags each time it starts.
The reconciler is unchanged.

- **The folders:** the parent folder of each `<root>/.agents/skills/*` link whose target holds a `SKILL.md`, which is the skill's `<store-path>/share/claude-skills`.
- **The project root:** git's top level, else the current directory, so a linked worktree reads and writes its own file.
- **The file:** `<root>/.agents/skills.json`, written atomically with those folders as `entries`, sorted and without duplicates, and left untouched when its bytes match.
  A `skills.json` git tracks is the project's own and is left as it is.
- **What it runs:** the next `agy` on `PATH` that isn't the wrapper, with `--add-dir <folder>` for each entry, then every argument it was given, unchanged and in order, through `exec`, so signals, the terminal and the exit status are the real program's.
  With no `.agents/skills/` it runs the real `agy` unchanged.
- **No real `agy` on `PATH`:** exit 1, with one line saying so.
- **Where it comes from:** `scripts/default.nix` builds it with `writeShellApplication`, and `flake.nix` exposes it as `packages.agy`.
  A dev shell puts it ahead of the real `agy` on `PATH`; "Where it lives" says how.
- **Limits:** it acts only on an `agy` started through it, not one an editor or another launcher starts.
  Each added folder becomes part of the agent's workspace, readable by its tools.

Rejected alternative, one `--add-dir /nix/store` in place of a flag per skill: it loads the same skills and needs no list, but the agent's workspace then takes in the whole store, every other project's sources and build outputs included, for every tool that reads or searches the workspace.
A flag per skill adds only the folders the project declared.

**Temporary:** the wrapper and the file make up for `agy` refusing a store path in a repository's `skills.json`.
Both are removed when `agy-loads-store-skills-unaided` shows `agy` loading an absolute store-path entry from a workspace `skills.json` with no `--add-dir`.

## Where it lives

Antigravity gets its own harness profile, and the wrapper and the file belong to it, on by default.

- **Before the layer split:** the wrapper stays where the wrapper branch puts it, `scripts/agy.bash` and `packages.agy`.
- **After the split:** the wrapper moves with the profile to `lib/harness/profiles/antigravity.nix`, the harness layer's one file for Antigravity.
- **This node doesn't wait on the split:** it has no `needs` on `harness-layer-folder`, and the split moves the wrapper with the rest.
- **On by default:** the `devshellSkills` module adds the package to the dev shell, and `devshellSkillsHook` returns it for a hand-wired shell, with an option to turn it off.

## Check

`tests/checks/agy-wrapper.bats`, with a stub `agy` later on `PATH` that records its arguments, in a fixture repository whose `.agents/skills/` holds links into store-like folders:

- the stub gets one `--add-dir <folder>` per skill, sorted, then the caller's arguments byte for byte;
- `skills.json` lists each folder once, sorted, and a second run leaves it untouched;
- with no `.agents/skills/` the stub gets the caller's arguments alone;
- a tracked `skills.json` is left as it is;
- with no other `agy` on `PATH` it exits non-zero with its message.

By hand, with the wrapper first on `PATH`: the end state's listing call names a project-only skill at its store path.
