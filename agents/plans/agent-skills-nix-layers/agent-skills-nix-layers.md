---
state: proposed
observed-commit: c8d68dc
needs:
  - internal-nix-split-by-layer
  - build-layer-folder
  - harness-layer-folder
  - checks-split-by-layer
  - layers-documented
  - home-manager-module-takes-a-package-set
  - package-set-repository-calls-the-one-home-manager-module
---

# agent-skills-nix is a build layer and a harness layer

## Observed state

Repository text, lineage ownership checks, and identifiers have already moved to `agent-skills-nix` (PRs #91, #92, #94, and #97).
However, `lib/internal.nix` still combines build and harness helpers, `lib/` and `tests/checks/` are flat rather than split by layer, and `agent-skills-nixpkgs` still carries its own Home Manager module.

## Desired state

- **Name:** the repository is `nhooey/agent-skills-nix`, and its README, `AGENTS.md`, flake description, and every reference to itself say so.
- **Installed skills survive the rename:** a skill installed under the lineage URL `github:nhooey/agent-skill-flake` is still recognised as this lineage's by reconcile, reap, purge, and uninstall.
- **Build layer, `lib/build/`:** turns skill folders into packages and flake outputs.
  It holds `mkSkillFlake`, `mkAllSkillsFlake`, frontmatter normalisation, skill names, renaming and prefixing, skill environments, combinations, aggregates, the marketplace helpers, and the skill checks.
- **Harness layer, `lib/harness/`:** puts built skills where each harness loads them.
  It holds one profile file per harness, the scope verbs (install, reconcile, uninstall, reap, purge, check, preview), the `agent-skills-nix` command, the dev-shell hook, and the Home Manager and nix-darwin modules.
- **Direction:** nothing in `lib/harness/` imports from `lib/build/`.
  The harness takes skills as `[ { name; drv; } ]` records, and the build layer's flake-output builders reach it only through `lib/harness/default.nix`.
- **No `lib/internal.nix`:** each of its functions lives in the layer that owns it.
- **Tests follow the layers:** `tests/build/` and `tests/harness/` each hold their layer's bats suites and check definitions.
- **Public surface:** `lib.<name>`, `homeManagerModules.default`, `darwinModules.default`, `flakeModules.*`, the apps, and the check names are the ones consumers already use.
- **One Home Manager module:** `nhooey/agent-skills-nixpkgs` has no module of its own and calls this one with its package set.

Consumers' flake inputs move to the new name in their own repositories, on a flake-input bump of theirs; that is outside this plan.

### Verification invariants

- `test ! -e lib/internal.nix`, and `grep --recursive --files-with-matches 'build/' lib/harness` prints nothing.
- `ls lib/harness/profiles` lists `default.nix` and one file per harness.
- `nix flake check` passes, and `flake-checks list` names every check it named before the split.
- In `agent-skills-nixpkgs`, `git ls-files lib/home-manager-module.nix modules` prints nothing and its `homeManagerModules.default` evaluates.
