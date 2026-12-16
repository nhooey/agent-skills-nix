---
state: proposed
needs: [home-manager-module-takes-a-package-set]
---

# The package-set repository calls this repository's Home Manager module

## Observed state

`nhooey/agent-skills-nixpkgs` carries its own 53-line `lib/home-manager-module.nix` (re-exported by `modules/home-manager.nix` and `modules/nixos.nix`) that runs `ln -sfn` into `target` with no lock, sentinel check, GC root, or reap.

## Desired state

- `nhooey/agent-skills-nixpkgs` defines `homeManagerModules.default` as `agent-skills-nix.lib.mkHomeManagerModule { packageSet = system: self.packages.${system}; optionName = "agent-skills"; }`.
- `lib/home-manager-module.nix`, `modules/home-manager.nix`, and `modules/nixos.nix` are removed from `agent-skills-nixpkgs`, and its README points here for module options.
- `programs.agent-skills.enable` and `.skills` keep their meaning, while `programs.agent-skills.target` is renamed via `lib.mkRenamedOptionModule` to `root` (setting `scope = "custom"` when set, else `scope = "personal"`).
- First activation adopts plain symlinks from the old module whose target holds this lineage's sentinel, leaving unmanaged entries intact and reported.
- In `agent-skills-nixpkgs`, `git ls-files lib/home-manager-module.nix modules` prints nothing, `homeManagerModules.default` evaluates as a function, `nix flake check` passes, and a module check with `skillNames` produces a reconcile activation script.

## Transition

- Replace the custom Home Manager module in `nhooey/agent-skills-nixpkgs` with `agent-skills-nix.lib.mkHomeManagerModule`, remove the old module files, update its README, and add module checks.
