---
title: The package-set repository calls this repository's Home Manager module
state: proposed
kind: implementation
part-of: agent-skills-nix-layers
needs: [home-manager-module-takes-a-package-set]
---

# The package-set repository calls this repository's Home Manager module

This node's work lands in `nhooey/skillspkgs`, which is being renamed `agent-skills-nixpkgs`, not in this repository.

That repository carries a Home Manager module of its own: `lib/home-manager-module.nix`, 53 lines, re-exported by `modules/home-manager.nix` and `modules/nixos.nix`.
It declares `programs.agent-skills` with `enable`, `target` and `skills`, and on activation runs `ln -sfn` for each `<skill>/share/claude-skills/*` into `target`: no lock, no sentinel check, no GC root, no reap of a skill that left the list, and one harness's path as the default.

- **Its `homeManagerModules.default`** is `agent-skills-nix.lib.mkHomeManagerModule { packageSet = system: self.packages.${system}; optionName = "agent-skills"; }`.
- **`lib/home-manager-module.nix`, `modules/home-manager.nix` and `modules/nixos.nix`** are removed, and its README points at this repository for the module's options.
- **`programs.agent-skills.enable` and `.skills`** mean what they meant.
- **`programs.agent-skills.target`** is renamed with `lib.mkRenamedOptionModule` to `root`; setting it also sets `scope = "custom"`, and leaving it unset gives `scope = "personal"`, the same folder as the old default for Claude Code.
- **Links the old module left** in the target are plain symlinks into the store with no lock entry.
  The first activation of the one module treats each as it treats any entry it didn't install: one whose target holds this lineage's sentinel is adopted and replaced, and any other is kept and reported.

## Check

In the package-set repository:

- `git ls-files lib/home-manager-module.nix modules` prints nothing;
- `nix eval .#homeManagerModules.default --apply builtins.isFunction` prints `true`, and `nix flake check` passes;
- a module check with `programs.agent-skills = { enable = true; skillNames = [ <one packaged skill> ]; }` gives an activation script that runs this repository's reconcile;
- on a machine whose skills folder holds links from the old module, one `home-manager switch` leaves every listed skill installed with a lock entry and a GC root, and prints no `unmanaged` line for a skill the configuration lists.
