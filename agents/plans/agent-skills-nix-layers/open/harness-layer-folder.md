---
title: The harness layer is lib/harness, one file per harness
state: proposed
kind: implementation
part-of: agent-skills-nix-layers
needs: [internal-nix-split-by-layer]
touches: [lib/harness, lib/agent-profiles.nix, lib/bash, lib/config/defaults.toml, lib/devshell-skills-hook.nix, lib/devshell-skills-flake-module.nix, lib/mk-devshell-skills-flake.nix, lib/templates, lib/options-agent-skill-flake.nix, lib/check-dependencies.nix, lib/root-check-dependencies.nix, home-manager-module.nix, darwin-module.nix, flake.nix, checks.nix, lib/default.nix]
---

# The harness layer is lib/harness, one file per harness

Everything that decides where a harness loads skills from, and puts them there:

| Part                 | Files in `lib/harness/`                                                                                                                                                                                                                   |
| -------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Profiles             | `profiles/claude-code.nix`, `profiles/codex.nix`, `profiles/cursor.nix`, each one harness's attribute set, and `profiles/default.nix`, which reads every sibling file and names each profile by its file name, with `resolveAgentProfile` |
| Scopes and the lock  | `bash/scope-prelude.bash`, `bash/scope.bash`, `bash/lock.bash`, `bash/ownership.bash`, `bash/content-hash.bash`, `bash/personal-scope.bash`, `bash/project-layout.bash`                                                                   |
| The reconciler       | `bash/reconcile.sh`, `bash/install.sh`, `bash/uninstall.sh`, `bash/preview.sh`, `bash/lineage-sweep.bash`, `bash/reap.sh`, `bash/purge.sh`, `bash/check.sh`, `bash/prune-gc-roots.sh`, with `shell-app.nix` and `verbs.nix`               |
| The command          | `cli.nix`, `bash/cli.sh`, `bash/apply.bash`, `bash/config.bash`, `config/defaults.toml`                                                                                                                                                   |
| The dev-shell hook   | `dev-shell/hook.nix`, `dev-shell/flake-module.nix`, `dev-shell/mk-devshell-skills-flake.nix`, `dev-shell/template-flake.nix`, `bash/init.sh`                                                                                              |
| The modules          | `modules/home-manager.nix`, `modules/darwin.nix`, `modules/options.nix`                                                                                                                                                                   |
| Check-dependency roots | `check-dependencies.nix`, `root-check-dependencies.nix`, `bash/root-check-dependencies.sh`: a dev-shell command about GC roots, with no skill in it                                                                                     |

- **A profile file** holds only data: `displayName`, `personalSuffix`, `projectSuffix`, and the optional `projectLink` and `personalTakesPrecedence`.
  Adding a harness is adding one file; the shell reads the resolved profile and has no branch on a harness's name.
- **`profiles/default.nix`** replaces `lib/agent-profiles.nix` and `lib/harness/profiles.nix`.
- **The harness takes skills as `[ { name; drv; } ]`** and reads a skill only through its store path and sentinel; it imports nothing from `lib/build/`.
- **`flake.nix`** points `homeManagerModules.default`, `darwinModules.default` and `flakeModules.devshellSkills` at the files' new places; the root `home-manager-module.nix` and `darwin-module.nix` are gone.
- **`lib.devshellSkillsHook` and `lib.mkDevshellSkillsFlake`** keep their names in `lib/default.nix`.

## Check

- `ls lib/harness/profiles` prints `claude-code.nix`, `codex.nix`, `cursor.nix` and `default.nix`.
- `nix eval --json .#lib.agentProfiles` prints the same JSON as on the parent commit.
- `grep --recursive --line-number 'build' lib/harness --include='*.nix'` shows no import of the build layer.
- `git ls-files home-manager-module.nix darwin-module.nix lib/bash lib/agent-profiles.nix` prints only the two install-phase files the build layer owns, until `build-layer-folder` lands, then nothing.
- `nix flake check` passes: the module suites, `install-codex-profile`, `project-scope-layout` and `devshell-skills-flake` included.
