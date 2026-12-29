# agent-skills-nix

A Nix flake library that builds skill packages and catalogs from agent-skill directories (`lib.mkSkillFlake`, `lib.mkAllSkillsFlake`, `lib.mkSkillRepoFlake`, `lib.mkSkillsEnv`, `lib.mkAggregateSkillsFlake`, `lib.mkCombination`, `lib.discoverCheckFragments`, `templates.default`), plus shared skill checks (`flakeModules.skillChecks`, `skill-lint`, `skill-budget-check`, `skill-shipped-links-check`, `skill-scripts-check`, `skill-public-leak-check`, `skill-lock-check`, `skill-preferences-check`), the Rust catalog reconciler (`skills-catalog-reconcile`, `reconcile`), the non-HM devShell onboarding hint (`lib.devShellSkillsHint`), and the Home Manager and nix-darwin modules under `modules/`.
The Nix builders live in `lib/`, build/check/activation scripts in `lib/bash/` and `lib/python/`, the Rust catalog reconciler in `pkgs/skills-catalog-reconcile/`, and the Home Manager and nix-darwin modules in `modules/home-manager/` and `modules/darwin/`.
The root flake has no skill inputs; the skills an agent uses while working here are declared in `.agents/skills.yaml` and reconciled into `.agents/skills/` via the Home Manager `skills-catalog` direnv hook or `nix run github:nhooey/agent-skills-nix#reconcile`.

## Build and test

`nix develop` enters the dev shell, with bats, jq and git.
Its `menu` lists every command; the ones for working here:

- `check` builds every check in `tests/default.nix`: the bats integration suites under `tests/integration/`, the unit tests under `tests/unit/`, the fixture skill flakes built from `tests/fixtures/examples/`, and the Home Manager and nix-darwin module tests.
- `flake-checks list` names the checks, and `flake-checks run <name>...`
  builds only those, with their logs.
- `fmt` formats Nix and shell files with treefmt.
- `update-flake` bumps the root flake's inputs.

## Deprecation policy

Every breaking rename or removal of a public contract requires a 1-cascade deprecation window:

- **Public flake library outputs (`lib.*`):** keep a compatibility alias emitting `lib.warn` (or `builtins.warn`) while forwarding to the replacement for at least one full bump cascade across downstream consumers.
- **NixOS, Home Manager, and nix-darwin module options:** forward retiring options with `lib.mkRenamedOptionModule` (or `constants.mkRenamedOptionModules` for option prefixes) so existing consumer configs keep evaluating with a deprecation warning for at least one full bump cascade.
- **`.agents/skills.yaml` manifest keys:** keep retiring keys accepted by `pkgs/skills-catalog-reconcile` and marked `"deprecated": true` in `schemas/skills.v1.schema.json` for at least one full bump cascade.
- **Removal:** delete the compatibility shim and deprecated schema property only after all downstream consumers have migrated and completed a full bump cascade.
