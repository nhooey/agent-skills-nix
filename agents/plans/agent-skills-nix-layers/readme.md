# agent-skills-nix layers

This plan splits `agent-skills-nix` into a build layer (`lib/build/`) and a harness layer (`lib/harness/`), with tests and documentation aligned to the two layers, and shares a single Home Manager module with `agent-skills-nixpkgs`.

- `layers/` covers splitting `lib/internal.nix`, moving files into `lib/build/` and `lib/harness/`, splitting checks, and updating documentation.
- `modules/` covers parameterizing the Home Manager module for a package set and adopting it in `agent-skills-nixpkgs`.
