---
title: agent-skills-nix is a build layer and a harness layer
state: proposed
kind: end-state
---

# agent-skills-nix is a build layer and a harness layer

- **Name:** the repository is `nhooey/agent-skills-nix`, and its README, `AGENTS.md`, flake description and every reference to itself say so.
- **Installed skills survive the rename:** a skill installed under the lineage URL `github:nhooey/agent-skill-flake` is still recognised as this lineage's by reconcile, reap, purge and uninstall.
- **Build layer, `lib/build/`:** turns skill folders into packages and flake outputs.
  It holds `mkSkillFlake`, `mkAllSkillsFlake`, frontmatter normalisation, skill names, renaming and prefixing, skill environments, combinations, aggregates, the marketplace helpers and the skill checks.
- **Harness layer, `lib/harness/`:** puts built skills where each harness loads them.
  It holds one profile file per harness, the scope verbs (install, reconcile, uninstall, reap, purge, check, preview), the `agent-skills-nix` command, the dev-shell hook and the Home Manager and nix-darwin modules.
- **Direction:** nothing in `lib/harness/` imports from `lib/build/`.
  The harness takes skills as `[ { name; drv; } ]` records, and the build layer's flake-output builders reach it only through `lib/harness/default.nix`.
- **No `lib/internal.nix`:** each of its functions lives in the layer that owns it.
- **Tests follow the layers:** `tests/build/` and `tests/harness/` each hold their layer's bats suites and check definitions.
- **Public surface:** `lib.<name>`, `homeManagerModules.default`, `darwinModules.default`, `flakeModules.*`, the apps and the check names are the ones consumers already use, apart from the renamed identifiers of `identifiers-move-to-agent-skills-nix`.
- **One Home Manager module:** the package-set repository, `nhooey/skillspkgs` (to be `agent-skills-nixpkgs`), has no module of its own and calls this one with its package set.

Consumers' flake inputs move to the new name in their own repositories, on a flake-input bump of theirs; that is outside this plan.

## Check

- `test ! -e lib/internal.nix`, and `grep --recursive --files-with-matches 'build/' lib/harness` prints nothing.
- `ls lib/harness/profiles` lists `default.nix` and one file per harness.
- `nix flake check` passes, and `flake-checks list` names every check it named before the split.
- In the package-set repository, `git ls-files lib/home-manager-module.nix modules` prints nothing and its `homeManagerModules.default` evaluates.
