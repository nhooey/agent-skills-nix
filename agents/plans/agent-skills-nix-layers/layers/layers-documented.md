---
state: proposed
needs: [build-layer-folder, harness-layer-folder, checks-split-by-layer]
touches: [README.md, AGENTS.md]
---

# README and AGENTS.md describe the two layers

## Observed state

`README.md`, `AGENTS.md`, and comments under `lib/` still refer to `lib/internal.nix` and `lib/agent-profiles.nix` instead of the build and harness layers.

## Desired state

- `AGENTS.md` names `lib/build/`, `lib/harness/`, `tests/build/`, and `tests/harness/`, and explains which layer owns a given change.
- `README.md` includes a "Layers" section near the top describing the two layers, the `[ { name; drv; } ]` boundary, and `agent-skills-nixpkgs` as the third layer outside this repository.
- `README.md` "Targeting other agents" documents adding a harness via `lib/harness/profiles/<harness>.nix` and lists a profile's attributes.
- `README.md` "Pitfalls" item 3 names `lib/build/` and `lib/harness/` as private in place of `lib/internal.nix`.
- `grep --recursive --line-number 'internal\.nix\|agent-profiles\.nix' README.md AGENTS.md lib tests` prints nothing, and `nix flake check` passes (formatter and link checker included).

## Transition

- Update `AGENTS.md`, `README.md`, and any remaining `internal.nix` comments in `lib/`, then verify with `grep` and `nix flake check`.
