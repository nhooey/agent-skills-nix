---
title: README and AGENTS.md describe the two layers
state: proposed
kind: implementation
part-of: agent-skills-nix-layers
needs: [build-layer-folder, harness-layer-folder, checks-split-by-layer]
touches: [README.md, AGENTS.md]
---

# README and AGENTS.md describe the two layers

- **`AGENTS.md`:** the layout paragraph names `lib/build/`, `lib/harness/` and `tests/build/`, `tests/harness/`, and says which layer a change belongs in: one that changes what a skill package holds is the build layer's, one that changes where or how a harness finds it is the harness layer's.
- **README, "Targeting other agents":** adding a harness is adding `lib/harness/profiles/<harness>.nix`; the section lists a profile's attributes.
- **README, "Pitfalls", item 3:** names `lib/build/` and `lib/harness/` as private, in place of `lib/internal.nix`.
- **README, a "Layers" section** near the top: the two layers, the `[ { name; drv; } ]` records between them, and the package-set repository as the third, outside this one.
- **Comments** in `lib/` that name `internal.nix` name the file the function is in.

## Check

- `grep --recursive --line-number 'internal\.nix\|agent-profiles\.nix' README.md AGENTS.md lib tests` prints nothing.
- `check` passes, the formatter and the link checker included.
