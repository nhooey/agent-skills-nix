---
state: proposed
needs:
  - internal-nix-split-by-layer
  - build-layer-folder
  - harness-layer-folder
  - checks-split-by-layer
  - layers-documented
  - home-manager-module-takes-a-package-set
  - package-set-repository-calls-the-one-home-manager-module
---

# agent-skills-nix is a build layer and a harness layer

Split `agent-skills-nix` into a build layer and a harness layer so packaging skills and installing them into agent harnesses evolve independently behind a clean boundary.
Expose a parameterized Home Manager module so `nhooey/agent-skills-nixpkgs` drops its duplicate module and reuses the shared implementation.

| Before | After |
| --- | --- |
| `lib/internal.nix` combines build and harness helpers in a flat `lib/` tree | `lib/build/` packages skills and `lib/harness/` installs them with one-way imports |
| `tests/checks/` and `checks.nix` mix build and harness test suites | `tests/build/` and `tests/harness/` mirror the two layers without changing check names |
| `nhooey/agent-skills-nixpkgs` maintains a separate Home Manager module | `lib.mkHomeManagerModule` parameterizes one shared Home Manager module for any package set |

**Scope:** Refactor / consolidation · Targets `nhooey/agent-skills-nix` and `nhooey/agent-skills-nixpkgs` · Constraint: zero public attribute or check-name regressions and zero `lib/harness/` imports from `lib/build/`.

## Desired state

- **Name:** the repository is `nhooey/agent-skills-nix`, and its `README.md`, `AGENTS.md`, flake description, and every self-reference say so.
- **Installed skills survive the rename:** a skill installed under the lineage URL `github:nhooey/agent-skill-flake` is still recognised as this lineage's by reconcile, reap, purge, and uninstall.
- **Build layer (`lib/build/`):** turns skill folders into packages and flake outputs.
  It holds `mkSkillFlake`, `mkAllSkillsFlake`, frontmatter normalisation, skill names, renaming and prefixing, skill environments, combinations, aggregates, the marketplace helpers, and the skill checks.
- **Harness layer (`lib/harness/`):** puts built skills where each harness loads them.
  It holds one profile file per harness, the scope verbs (`install`, `reconcile`, `uninstall`, `reap`, `purge`, `check`, `preview`), the `agent-skills-nix` command, the dev-shell hook, and the Home Manager and nix-darwin modules.
- **Direction:** nothing in `lib/harness/` imports from `lib/build/`.
  The harness takes skills as `[ { name; drv; } ]` records, and the build layer's flake-output builders reach it only through `lib/harness/default.nix`.
- **No `lib/internal.nix`:** each of its functions lives in the layer that owns it.
- **Tests follow the layers:** `tests/build/` and `tests/harness/` each hold their layer's bats suites and check definitions.
- **Public surface:** `lib.<name>`, `homeManagerModules.default`, `darwinModules.default`, `flakeModules.*`, the apps, and the check names are the ones consumers already use.
- **One Home Manager module:** `nhooey/agent-skills-nixpkgs` has no module of its own and calls this one with its package set.

### Check

- `test ! -e lib/internal.nix`, and `grep --recursive --files-with-matches 'build/' lib/harness` prints nothing.
- `ls lib/harness/profiles` lists `default.nix` and one file per harness.
- `nix flake check` passes, and `flake-checks list` names every check it named before the split.
- In `nhooey/agent-skills-nixpkgs`, `git ls-files lib/home-manager-module.nix modules` prints nothing and its `homeManagerModules.default` evaluates.

## Scope boundaries

### Non-Goals

- **Downstream consumer flake-input renames:** updating consumers' flake inputs to the new repository name happens in their own repositories during a flake-input bump.
- **Antigravity project skill loading:** owned by [Antigravity project skills](../antigravity-project-skills/_0-overview.md).

### Rabbit Holes

> [!WARNING]
>
> Do not bundle behavior changes or public attribute renames into the layer split; keep derivations and check names invariant across the move.
> Do not let harness modules or tests import `lib/build/` helpers directly; pass `[ { name; drv; } ]` records across the boundary.

## Architecture and domains

```mermaid
flowchart LR
  Build["Build layer (lib/build/)"] -->|"[ { name; drv; } ]"| Harness["Harness layer (lib/harness/)"]
  Harness --> Modules["Home Manager / nix-darwin modules"]
  PkgSet["agent-skills-nixpkgs"] -->|"packageSet"| Modules
```

| Domain | Owns | Directory |
| --- | --- | --- |
| Layers | Splitting `lib/internal.nix`, moving files into `lib/build/` and `lib/harness/`, splitting checks, and updating documentation | [`layers/`](layers/) |
| Modules | Parameterizing the Home Manager module for a package set and adopting it in `nhooey/agent-skills-nixpkgs` | [`modules/`](modules/) |
