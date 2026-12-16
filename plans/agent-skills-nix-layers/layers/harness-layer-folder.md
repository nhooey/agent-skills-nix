---
state: proposed
needs: [internal-nix-split-by-layer]
touches: [lib/harness, lib/agent-profiles.nix, lib/bash, lib/config/defaults.toml, lib/devshell-skills-hook.nix, lib/devshell-skills-flake-module.nix, lib/mk-devshell-skills-flake.nix, lib/templates, lib/options-agent-skills-nix.nix, lib/check-dependencies.nix, lib/root-check-dependencies.nix, home-manager-module.nix, darwin-module.nix, flake.nix, checks.nix, lib/default.nix]
---

# The harness layer is lib/harness, one file per harness

## Observed state

Harness profiles live together in `lib/agent-profiles.nix`, reconciler scripts sit in `lib/bash/`, dev-shell helpers live at the top of `lib/`, and the Home Manager and nix-darwin modules sit at the repository root.

## Desired state

Everything that decides where a harness loads skills from and puts them there lives under `lib/harness/`:

| Part | Files in `lib/harness/` |
| --- | --- |
| Profiles | `profiles/claude-code.nix`, `profiles/codex.nix`, `profiles/cursor.nix`, each one harness's attribute set, and `profiles/default.nix`, which reads every sibling file and names each profile by its file name, with `resolveAgentProfile` |
| Scopes and the lock | `bash/scope-prelude.bash`, `bash/scope.bash`, `bash/lock.bash`, `bash/ownership.bash`, `bash/content-hash.bash`, `bash/personal-scope.bash`, `bash/project-layout.bash` |
| The reconciler | `bash/reconcile.sh`, `bash/install.sh`, `bash/uninstall.sh`, `bash/preview.sh`, `bash/lineage-sweep.bash`, `bash/reap.sh`, `bash/purge.sh`, `bash/check.sh`, `bash/prune-gc-roots.sh`, with `shell-app.nix` and `verbs.nix` |
| The command | `cli.nix`, `bash/cli.sh`, `bash/apply.bash`, `bash/config.bash`, `config/defaults.toml` |
| The dev-shell hook | `dev-shell/hook.nix`, `dev-shell/flake-module.nix`, `dev-shell/mk-devshell-skills-flake.nix`, `dev-shell/template-flake.nix`, `bash/init.sh` |
| The modules | `modules/home-manager.nix`, `modules/darwin.nix`, `modules/options.nix` |
| Check-dependency roots | `check-dependencies.nix`, `root-check-dependencies.nix`, `bash/root-check-dependencies.sh` |

- Each profile file holds only data (`displayName`, `personalSuffix`, `projectSuffix`, and optional `projectLink` and `personalTakesPrecedence`), so adding a harness is adding one file.
- `profiles/default.nix` replaces `lib/agent-profiles.nix` and `lib/harness/profiles.nix`.
- The harness takes skills as `[ { name; drv; } ]` and imports nothing from `lib/build/`.
- `flake.nix` points `homeManagerModules.default`, `darwinModules.default`, and `flakeModules.devshellSkills` at their new paths, and the root module files are removed.
- `lib.devshellSkillsHook` and `lib.mkDevshellSkillsFlake` keep their names in `lib/default.nix`, `nix eval --json .#lib.agentProfiles` matches the parent commit, and `nix flake check` passes.

## Transition

- Split `lib/agent-profiles.nix` into `lib/harness/profiles/*.nix` and `profiles/default.nix`.
- Move harness scripts, config, dev-shell helpers, check-dependency roots, and modules into `lib/harness/`, update references in `flake.nix`, `lib/default.nix`, and `checks.nix`, and run `nix flake check`.
