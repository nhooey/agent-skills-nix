---
title: The Home Manager module can be called with a package set
state: proposed
kind: implementation
part-of: agent-skills-nix-layers
needs: [harness-layer-folder]
touches: [lib/harness/modules/home-manager.nix, lib/harness/modules/options.nix, lib/default.nix, flake.nix, tests/harness/modules, README.md]
---

# The Home Manager module can be called with a package set

`homeManagerModules.default` takes its skills as a list of derivations, `programs.<name>.skills`, or finds them in `home.packages`.
A package-set flake wants the same module with its own packages offered by name.

- **`lib.mkHomeManagerModule { packageSet ? null, optionName ? "agent-skills-nix" }`** returns the module.
  `homeManagerModules.default` is that function called with no arguments.
- **`packageSet`** is a function from a system to an attribute set of skill and skills-env derivations, such as a flake's `packages.<system>`.
- **`programs.<optionName>.skillNames`**, declared only when `packageSet` is given: a list of attribute names, each resolved against the set for the host's system and added to `skills`.
  An unknown name fails at evaluation, listing the names the set holds.
- **Everything else is the one module's:** `agent`, `scope`, `root`, `autoDiscover`, the reconcile and reap on activation, the lock, the sentinels and the GC roots.
- **`optionName`** lets a package-set flake keep the option path its users already set.

## Check

Module checks, on the mock Home Manager of `tests/harness/modules/`:

- a configuration with `packageSet` holding the alpha and beta fixtures and `skillNames = [ "agent-skill-alpha" ]` gives an activation script whose reconcile declares exactly alpha;
- `skillNames = [ "missing" ]` fails evaluation with a message naming `agent-skill-alpha` and `agent-skill-beta`;
- the module called with no arguments has no `skillNames` option, and evaluates to the same activation script as on the parent commit.
