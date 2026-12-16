---
state: proposed
needs: [internal-nix-split-by-layer]
touches: [lib/build, lib/default.nix, lib/marketplace.nix, lib/mk-skill-flake.nix, lib/mk-all-skills-flake.nix, lib/mk-aggregate-skills-flake.nix, lib/mk-combination.nix, lib/mk-skills-env.nix, lib/with-name-prefix.nix, lib/normalize-frontmatter.nix, lib/skill-name.nix, lib/skill-checks.nix, lib/skill-checks-flake-module.nix, lib/bash, lib/config, flake.nix, checks.nix]
---

# The build layer's files are in lib/build

## Observed state

Build-layer builders, helpers, and skill checks still sit directly under `lib/`, `lib/bash/`, and `lib/config/`.

## Desired state

Everything that turns a skill folder into a package or a flake's outputs lives in `lib/build/` beside the two files `internal-nix-split-by-layer` creates:

| Group | Files in `lib/build/` |
| --- | --- |
| One skill | `mk-skill-flake.nix`, `skill.nix`, `normalize-frontmatter.nix`, `bash/mk-skill-install-phase.bash` |
| Names | `naming.nix`, `skill-name.nix` |
| Prefixing | `with-name-prefix.nix`, `bash/with-name-prefix-install-phase.bash` |
| Many skills | `mk-all-skills-flake.nix`, `mk-skills-env.nix` |
| Combinations | `mk-combination.nix` |
| Aggregates | `mk-aggregate-skills-flake.nix` |
| Marketplace | `marketplace.nix`, holding `withNamePrefixSource`, `mkPrefixedInstaller`, and `installCommandFor` |
| Skill checks | `checks/skill-checks.nix`, `checks/flake-module.nix`, `checks/bash/skill-layout-check.sh`, `checks/bash/skill-description-check.sh`, `checks/config/skill-checks*` |

- `lib/default.nix` stays the public entry point and keeps every attribute name; it reads the builders from `./build` and takes `mkInstaller`, `resolveAgentProfile`, and `agentProfiles` from `./harness` directly, so `marketplace.nix` no longer re-exports harness functions.
- The flake-output builders (`mkSkillFlake`, `mkAllSkillsFlake`, `mkAggregateSkillsFlake`, `mkCombination`) import `../harness` (`default.nix`) and no file inside it.
- `skill.nix`, `naming.nix`, `skill-name.nix`, `normalize-frontmatter.nix`, `with-name-prefix.nix`, and `mk-skills-env.nix` import nothing from the harness.
- `flakeModules.skillChecks` points at `lib/build/checks/flake-module.nix`.
- `nix eval --json .#lib --apply builtins.attrNames` matches the parent commit, `nix flake check` passes, and the drvPath of `checks.<system>.example-skill-layout` equals the parent commit's.

## Transition

- Move the build-layer files with `git mv` into `lib/build/` and `lib/build/checks/`.
- Update imports in `lib/default.nix`, `flake.nix`, `checks.nix`, and the moved files, then verify attribute names, drvPaths, and `nix flake check`.
