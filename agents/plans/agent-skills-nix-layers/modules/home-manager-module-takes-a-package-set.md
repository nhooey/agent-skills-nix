---
state: proposed
needs: [harness-layer-folder]
touches: [lib/harness/modules/home-manager.nix, lib/harness/modules/options.nix, lib/default.nix, flake.nix, tests/harness/modules, README.md]
---

# The Home Manager module can be called with a package set

## Observed state

`homeManagerModules.default` accepts skills as a list of derivations (`programs.<name>.skills`) or via `home.packages` auto-discovery, but cannot be parameterized with a package set to offer skills by name.

## Desired state

- `lib.mkHomeManagerModule { packageSet ? null, optionName ? "agent-skills-nix" }` returns the Home Manager module, and `homeManagerModules.default` is that function called with no arguments.
- `packageSet` is a function from a system to an attribute set of skill and skills-env derivations, such as a flake's `packages.<system>`.
- `programs.<optionName>.skillNames` is declared only when `packageSet` is given, resolving each attribute name against the host system's package set and failing evaluation with the available names when unknown.
- All other options and behaviors (`agent`, `scope`, `root`, `autoDiscover`, activation reconcile and reap, lock, sentinels, and GC roots) stay shared in the one module.
- Module checks on the mock Home Manager in `tests/harness/modules/` verify `skillNames` resolution, unknown-name evaluation failure, and backward compatibility with the no-argument default module.

## Transition

- Parameterize `lib/harness/modules/home-manager.nix` and `options.nix` into `lib.mkHomeManagerModule`, export it from `lib/default.nix`, and wire `homeManagerModules.default` in `flake.nix`.
- Add module checks under `tests/harness/modules/` and document `mkHomeManagerModule` in `README.md`.
