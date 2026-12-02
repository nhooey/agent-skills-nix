---
title: Checks and bats suites are split by layer
state: proposed
kind: implementation
part-of: agent-skills-nix-layers
needs: [build-layer-folder, harness-layer-folder]
touches: [checks.nix, tests/checks, tests/fixtures.nix, tests/modules, tests/lib, tests/build, tests/harness, scripts/flake-checks.bash]
---

# Checks and bats suites are split by layer

`checks.nix` is about 2,100 lines defining some 150 checks, over 56 bats files in `tests/checks/`.

- **`tests/build/checks.nix`** defines the checks that build something and look at the result, with their bats files in `tests/build/`:
  the `example-skill-layout`, `-extra-files-*`, `-rename-*`, `-script-inputs` suites, `example-skills-dir-aggregate-builds`, `-per-skill`, `-rename-fn`, `with-name-prefix-*`, `aggregate-cherry-pick`, `skill-layout-check` and `skill-description-check`.
- **`tests/harness/checks.nix`** defines the checks that install into a target and look at it, with their bats files in `tests/harness/`:
  every `install`, `reconcile`, `uninstall`, `reap`, `purge`, `preview` suite, `install-scope`, `install-codex-profile`, `project-scope-layout`, `project-reconcile-personal-scope`, the GC-root suites, `cli-*`, `user-config-resolve`, `init-scaffolds`, `devshell-*`, `mk-installer-arbitrary`, `mk-prefixed-installer`, `root-check-dependencies`, and the Home Manager and nix-darwin module checks with `tests/harness/modules/`.
- **`checks.nix`** at the root imports both and merges them, with the fixtures of `tests/fixtures.nix` and `tests/lib/bats-helpers.bash` shared.
- **A harness check** gets its skills from the fixtures as `[ { name; drv; } ]` or as a built app, never by calling a build-layer function itself.
- **Check names** don't change.

## Check

- `flake-checks list | sort` prints the same lines on this node's commit and on its parent.
- `wc --lines checks.nix` is under 120, and `git ls-files tests/checks` prints nothing.
- `grep --line-number 'lib/build\|lib.mkSkill\|mkAllSkillsFlake' tests/harness/checks.nix` prints nothing.
- `nix flake check` passes.
