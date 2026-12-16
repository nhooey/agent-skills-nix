---
state: proposed
observed-commit: c8d68dc
touches: [scripts/agy.bash, scripts/default.nix, flake.nix, lib/devshell-skills-flake-module.nix, lib/devshell-skills-hook.nix, tests/checks/agy-wrapper.bats, checks.nix]
---

# The agy wrapper writes skills.json at launch and adds each skill's store folder

## Observed state

PR #88 (`710edb4`) landed `scripts/agy.bash`, `scripts/default.nix`, `packages.agy` in `flake.nix`, and `tests/checks/agy-wrapper.bats` in `checks.nix`, and PR #90 (`abe2aa7`) added `nix-devshell-cached-exports --exec` delegation when present.
`packages.agy` is not yet added by default in `lib/devshell-skills-flake-module.nix` or returned by `lib/devshell-skills-hook.nix` with an opt-out option.

## Desired state

- `packages.agy` writes `<root>/.agents/skills.json` atomically with the sorted, deduplicated `<store-path>/share/claude-skills` folders of `<root>/.agents/skills/*` links whose targets hold `SKILL.md`, leaving it untouched when bytes match or when git tracks `skills.json`.
- It execs the next `agy` on `PATH` (via `nix-devshell-cached-exports --exec` when available) with `--add-dir <folder>` per entry followed by the caller's arguments unchanged, or exits 1 with one line if no real `agy` is on `PATH`.
- `devshellSkills` adds `packages.agy` to the dev shell on by default, and `devshellSkillsHook` returns it for hand-wired shells, with an option to turn it off.
- After the layer split, the wrapper moves with Antigravity's profile to `lib/harness/profiles/antigravity.nix`.
- One `--add-dir` per skill is used rather than `--add-dir /nix/store`, so only declared skill folders enter the agent's workspace.
- Both the wrapper and `.agents/skills.json` are temporary and removed when `agy-loads-store-skills-unaided` shows `agy` loads absolute store-path entries from a workspace `skills.json` without `--add-dir`.

## Transition

- Wire `packages.agy` into `lib/devshell-skills-flake-module.nix` and `lib/devshell-skills-hook.nix` on by default with an opt-out option.
- Add dev-shell integration tests in `checks.nix` and verify with `nix flake check` and a manual `agy --print` listing check.
