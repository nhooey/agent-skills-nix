# agent-skills-nix

A Nix flake library that builds skill packages and catalogs from agent-skill directories (`lib.mkSkillFlake`, `lib.mkAllSkillsFlake`, `lib.mkSkillsEnv`, `lib.mkAggregateSkillsFlake`, `lib.mkCombination`), plus shared skill checks (`flakeModules.skillChecks`, `skill-lint`, `skill-budget-check`, `skill-lock-check`, `skill-preferences-check`), the Rust catalog reconciler (`skills-catalog-reconcile`, `reconcile`), and the Home Manager and nix-darwin modules at the root.
The Nix builders live in `lib/`, build/check/activation scripts in `lib/bash/` and `lib/python/`, the Rust catalog reconciler in `tools/skills-catalog-reconcile/`, and the Home Manager and nix-darwin modules at the root.
The root flake has no skill inputs; the skills an agent uses while working here are declared in `.agents/skills.yaml` and reconciled into `.agents/skills/` via the Home Manager `skills-catalog` direnv hook or `nix run github:nhooey/agent-skills-nix#reconcile`.

## Build and test

`nix develop` enters the dev shell, with bats, jq and git.
Its `menu` lists every command; the ones for working here:

- `check` builds every check in `checks.nix`: the bats suites under `tests/`, the fixture skill flakes built from `tests/example-*`, and the Home Manager and nix-darwin module tests.
- `flake-checks list` names the checks, and `flake-checks run <name>...`
  builds only those, with their logs.
- `fmt` formats Nix and shell files with treefmt.
- `update-flake` bumps the root flake's inputs.
