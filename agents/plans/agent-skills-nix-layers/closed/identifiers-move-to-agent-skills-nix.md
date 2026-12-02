---
title: Identifiers move to agent-skills-nix, with the old ones still read
state: implemented
implemented-by: branch identifiers-move-to-agent-skills-nix
kind: implementation
part-of: agent-skills-nix-layers
needs: [lineage-accepts-both-upstream-urls]
touches: [flake.nix, home-manager-module.nix, darwin-module.nix, lib/options-agent-skill-flake.nix, lib/devshell-skills-flake-module.nix, lib/devshell-skills-hook.nix, lib/internal.nix, lib/bash, lib/config/defaults.toml, checks.nix, tests/checks, README.md]
---

# Identifiers move to agent-skills-nix, with the old ones still read

Every identifier that carries `agent-skill-flake` moves to `agent-skills-nix`, while each old identifier stays readable through an alias or fallback per the table below.

## Each identifier

Each identifier and how the old one stays readable:

| Identifier                                                                                            | Becomes                                                 | The old one                                                                        |
| ----------------------------------------------------------------------------------------------------- | ------------------------------------------------------- | ---------------------------------------------------------------------------------- |
| the `agent-skill-flake` command, package and app                                                      | `agent-skills-nix`                                      | `packages.agent-skill-flake` and the app stay as aliases of the same derivation    |
| `programs.agent-skill-flake.*` (Home Manager)                                                         | `programs.agent-skills-nix.*`                           | `lib.mkRenamedOptionModule` for each option                                        |
| `services.agent-skill-flake.*` (nix-darwin)                                                           | `services.agent-skills-nix.*`                           | `lib.mkRenamedOptionModule` for each option                                        |
| `agent-skill-flake.devshellSkills.*` (flake-parts)                                                    | `agent-skills-nix.devshellSkills.*`                     | `lib.mkRenamedOptionModule` for each option                                        |
| `AGENT_SKILL_FLAKE_PROJECT_UPDATE_COMMAND`, `_PERSONAL_UPDATE_COMMAND`, `_PERSONAL_DIR`, `_GC_LOCK_TIMEOUT` | `AGENT_SKILLS_NIX_*`                                    | read when the new one is unset, so a sub-flake locked to an older hook still works |
| `<target>/.agent-skill-flake-lock.json`                                                               | `.agent-skills-nix-lock.json`                           | read when the new file is absent, then written under the new name and removed      |
| `<skill>/.agent-skill-flake-managed.json`, the sentinel                                               | `.agent-skills-nix-managed.json`                        | `is_ours_live` reads either; a rebuilt skill carries the new one                   |
| `${XDG_CONFIG_HOME}/agent-skill-flake/config.toml` and the project's `config.local.toml`              | `agent-skills-nix/`                                     | read when the new file is absent, with one line naming the move                    |
| `<git-common-dir>/agent-skill-flake`                                                                  | `<git-common-dir>/agent-skills-nix`                     | moved on the first run that finds it                                               |
| the `.pre-agent-skill-flake` backup suffix                                                            | `.pre-agent-skills-nix`                                 | existing backups keep their name                                                   |
| the git hook key `hook.agent-skill-flake-sync.*`                                                      | `hook.agent-skills-nix-sync.*`                          | `apply` removes the old key when it writes the new                                 |
| the exclude block's begin and end lines                                                               | unchanged                                               | their exact wording is what finds the block                                        |
| `lib/options-agent-skill-flake.nix`                                                                   | `lib/options-agent-skills-nix.nix` (`harness-layer-folder` moves it to `lib/harness/modules/options.nix`) | none; the file is private |
| the `agent-skill-` package-key prefix (`defaultPackagePrefix`)                                        | unchanged                                               | it names a skill package, not this repository                                      |

The `agy` wrapper package of `agy-wrapper-in-dev-shell` and the `.agents/skills.json` it writes carry no repository name, so they have no old one.

## Check

- A bats suite sets up a target with the old lock, an old-sentinel skill and the old config file, runs reconcile built from this node, and finds the new lock, no old lock, the skill replaced, and the config's settings applied.
- The module tests evaluate a configuration that sets only `programs.agent-skill-flake.*` and one that sets only `programs.agent-skills-nix.*` to the same activation script.
- `grep --recursive --line-number 'agent-skill-flake\|AGENT_SKILL_FLAKE' lib flake.nix` matches only the lines that read an old identifier, each beside a comment saying so.
