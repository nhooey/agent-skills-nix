---
state: proposed
touches: [lib/internal.nix, lib/build, lib/harness, lib/default.nix, lib/marketplace.nix, lib/mk-skill-flake.nix, lib/mk-all-skills-flake.nix, lib/mk-aggregate-skills-flake.nix, lib/mk-combination.nix, lib/mk-devshell-skills-flake.nix, flake.nix, checks.nix, home-manager-module.nix]
---

# lib/internal.nix is split by layer

## Observed state

`lib/internal.nix`, about 950 lines, is imported by nine files and holds both build-layer and harness-layer functions.

## Desired state

Each function from `lib/internal.nix` lives, body unchanged, in a file of the layer that owns it:

| Destination | Functions |
| --- | --- |
| `lib/build/naming.nix` | `defaultPackagePrefix`, `skillKeysWithPrefix`, `sliceNixDate`, `parseRepoSlug`, `mkRenameContext`, `applyRename`, `mkPackageKey`, `resolveNamespace`, `resolveSkillNaming`, and the names re-exported from `skill-name.nix` |
| `lib/build/skill.nix` | `mkSentinel`, `mkSkill`, `discoverSkills` |
| `lib/build/default.nix` | the build layer's one attribute set, joining the two files above |
| `lib/harness/shell-app.nix` | `skillsArrayBody`, `scopePrelude`, `mkShellApp`, `projectLinkEnv`, `projectScopeModules`, `reconcileModules`, `agentEnv` |
| `lib/harness/verbs.nix` | `mkInstaller`, `mkLineageSweep`, `mkReap`, `mkPurge`, `mkCheck`, `mkPruneGcRoots`, `mkReconcile`, `mkUninstall`, `mkPreview`, `mkAppSuite` |
| `lib/harness/cli.nix` | `mkCli`, `mkInit` |
| `lib/harness/profiles.nix` | `agentProfiles`, `resolveAgentProfile` |
| `lib/harness/default.nix` | the harness layer's one attribute set, joining the four files above |
| `lib/systems.nix` | `forAllSystems`, used by both layers |

- Each file takes `{ nixpkgs }`, as `internal.nix` does.
- Every importer of `internal.nix` imports only the layer it uses: the modules and `mk-devshell-skills-flake.nix` import the harness alone, while `checks.nix` and the flake-output builders import both.
- No function changes, so no derivation changes.
- `test ! -e lib/internal.nix`, no file under `lib/build/` or `lib/harness/` is over 450 lines, and `grep --recursive --line-number 'build' lib/harness/*.nix` shows no import of the build layer.
- `nix eval --raw .#packages.<system>.agent-skill-flake.drvPath` and `nix eval --raw .#apps.<system>.reap.program` match the parent commit, and `nix flake check` passes with no change under `tests/`.

## Transition

- Extract each function group from `lib/internal.nix` into its target file under `lib/build/`, `lib/harness/`, and `lib/systems.nix`, keeping `./bash/...` paths pointing to `../bash/...` until `harness-layer-folder` moves the shell scripts.
- Update all importers of `lib/internal.nix`, remove `lib/internal.nix`, and verify derivation paths and `nix flake check`.
