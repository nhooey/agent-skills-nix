---
title: lib/internal.nix is split by layer
state: proposed
kind: implementation
part-of: agent-skills-nix-layers
touches: [lib/internal.nix, lib/build, lib/harness, lib/default.nix, lib/marketplace.nix, lib/mk-skill-flake.nix, lib/mk-all-skills-flake.nix, lib/mk-aggregate-skills-flake.nix, lib/mk-combination.nix, lib/mk-devshell-skills-flake.nix, flake.nix, checks.nix, home-manager-module.nix]
---

# lib/internal.nix is split by layer

`lib/internal.nix`, about 950 lines, is imported by nine files and holds both layers.
Each function moves, body unchanged, to a file of the layer that owns it:

| Destination                  | Functions                                                                                                                                                                 |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `lib/build/naming.nix`       | `defaultPackagePrefix`, `skillKeysWithPrefix`, `sliceNixDate`, `parseRepoSlug`, `mkRenameContext`, `applyRename`, `mkPackageKey`, `resolveNamespace`, `resolveSkillNaming`, and the names re-exported from `skill-name.nix` |
| `lib/build/skill.nix`        | `mkSentinel`, `mkSkill`, `discoverSkills`                                                                                                                                 |
| `lib/build/default.nix`      | the build layer's one attribute set, joining the two files above                                                                                                          |
| `lib/harness/shell-app.nix`  | `skillsArrayBody`, `scopePrelude`, `mkShellApp`, `projectLinkEnv`, `projectScopeModules`, `reconcileModules`, `agentEnv`                                                  |
| `lib/harness/verbs.nix`      | `mkInstaller`, `mkLineageSweep`, `mkReap`, `mkPurge`, `mkCheck`, `mkPruneGcRoots`, `mkReconcile`, `mkUninstall`, `mkPreview`, `mkAppSuite`                                |
| `lib/harness/cli.nix`        | `mkCli`, `mkInit`                                                                                                                                                         |
| `lib/harness/profiles.nix`   | `agentProfiles`, `resolveAgentProfile`                                                                                                                                    |
| `lib/harness/default.nix`    | the harness layer's one attribute set, joining the four files above                                                                                                       |
| `lib/systems.nix`            | `forAllSystems`, used by both layers                                                                                                                                      |

- Each file takes `{ nixpkgs }`, as `internal.nix` does.
- The harness files name `./bash/...` paths; until `harness-layer-folder` moves the shell, they name `../bash/...`.
- Every importer of `internal.nix` imports the layer it uses: the modules and `mk-devshell-skills-flake.nix` the harness alone, `checks.nix` and the flake-output builders both.
- No function changes, so no derivation changes.

## Check

- `test ! -e lib/internal.nix`, and no file under `lib/build/` or `lib/harness/` is over 450 lines.
- `grep --recursive --line-number 'build' lib/harness/*.nix` shows no import of the build layer.
- `nix eval --raw .#packages.<system>.agent-skill-flake.drvPath` and `nix eval --raw .#apps.<system>.reap.program` print the same paths on this node's commit and on its parent.
- `nix flake check` passes with no change under `tests/`.
