---
state: proposed
needs: [build-layer-folder, harness-layer-folder]
touches: [checks.nix, tests/checks, tests/fixtures.nix, tests/modules, tests/lib, tests/build, tests/harness, scripts/flake-checks.bash]
---

# Checks and bats suites are split by layer

## Observed state

`checks.nix` is about 2,100 lines defining some 150 checks over 56 bats files in `tests/checks/`.

## Desired state

- `tests/build/checks.nix` defines the build-layer checks with their bats files in `tests/build/` (`example-skill-layout`, `-extra-files-*`, `-rename-*`, `-script-inputs`, `example-skills-dir-aggregate-builds`, `-per-skill`, `-rename-fn`, `with-name-prefix-*`, `aggregate-cherry-pick`, `skill-layout-check`, and `skill-description-check`).
- `tests/harness/checks.nix` defines the harness-layer checks with their bats files in `tests/harness/` (every `install`, `reconcile`, `uninstall`, `reap`, `purge`, `preview` suite, `install-scope`, `install-codex-profile`, `project-scope-layout`, `project-reconcile-personal-scope`, GC-root suites, `cli-*`, `user-config-resolve`, `init-scaffolds`, `devshell-*`, `mk-installer-arbitrary`, `mk-prefixed-installer`, `root-check-dependencies`, and the Home Manager and nix-darwin module checks with `tests/harness/modules/`).
- Root `checks.nix` is under 120 lines, imports both files and merges them, and shares `tests/fixtures.nix` and `tests/lib/bats-helpers.bash`.
- Harness checks consume skills from fixtures as `[ { name; drv; } ]` or built apps, never calling build-layer functions directly (`grep --line-number 'lib/build\|lib.mkSkill\|mkAllSkillsFlake' tests/harness/checks.nix` prints nothing).
- Check names do not change (`flake-checks list | sort` matches the parent commit), `git ls-files tests/checks` prints nothing, and `nix flake check` passes.

## Transition

- Split `checks.nix` into `tests/build/checks.nix` and `tests/harness/checks.nix` and move the bats files and module checks into `tests/build/` and `tests/harness/`.
- Update `scripts/flake-checks.bash` if needed and verify check names and `nix flake check`.
