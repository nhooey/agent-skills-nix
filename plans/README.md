# Plans

Active multi-step plans for `agent-skills-nix` live under `plans/` as domain-first Markdown graphs.
Run `plans status --plans plans` for rollups and `plans ready --plans plans` for unblocked work waves.

## Active plans

| Plan | Kind | Essence |
| --- | --- | --- |
| [agent-skills-nix layers](agent-skills-nix-layers/_0-overview.md) | Refactor / consolidation | Split `agent-skills-nix` into a build layer (`lib/build/`) and a harness layer (`lib/harness/`), align tests and docs, and share one parameterized Home Manager module with `agent-skills-nixpkgs`. |
| [Antigravity project skills](antigravity-project-skills/_0-overview.md) | CLI interaction | Let Antigravity (`agy`) load a repository's Nix-store project skills without copying them into the checkout through a temporary `agy` wrapper and `.agents/skills.json`. |

## Boundaries & cross-plan order

- **`agent-skills-nix-layers` vs. `antigravity-project-skills`:** The two plans are independent; `antigravity-project-skills` ships its wrapper without waiting on the layer split, and any subsequent move of the wrapper into `lib/harness/profiles/` follows whichever plan lands second.
- **`agent-skills-nix-layers`:** Owns internal layering of `lib/`, `tests/`, docs, and the shared Home Manager module with `nhooey/agent-skills-nixpkgs`; migrating downstream consumers' flake input names happens in those repositories.
- **`antigravity-project-skills`:** Owns the temporary `agy` wrapper, `.agents/skills.json` exclusion, documentation, and retirement probe; reconciler behavior for other harnesses remains unchanged.
