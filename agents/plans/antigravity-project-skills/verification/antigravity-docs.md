---
state: proposed
observed-commit: c8d68dc
needs: [skills-json-exclude-handling, agy-wrapper-in-dev-shell, antigravity-preferences-lookup]
touches: [README.md, AGENTS.md]
---

# README documents Antigravity and the agy wrapper

## Observed state

PR #88 (`710edb4`) added an initial 28-line section for `packages.agy` to `README.md`, but dev-shell integration options, the preferences lookup note, `AGENTS.md` updates, and the link to the discovery report and retirement probe are not yet complete.

## Desired state

- "Targeting other agents" documents Antigravity loading project store skills through the `agy` wrapper, which writes `.agents/skills.json` and adds `--add-dir` for each skill's folder.
- "Install scope" notes that `.agents/skills/<name>` stays a link into the store, `.agents` must be a real directory for `agy` to walk it, and a committed `skills.json` is left unchanged.
- The wrapper section documents `packages.agy`, dev-shell integration and opt-out, that it acts only on an `agy` started through it, and that each skill's store folder becomes a workspace folder.
- Documentation states that the wrapper and `.agents/skills.json` are temporary, names the retirement probe, includes the preferences note from `antigravity-preferences-lookup`, and links to the discovery report.
- `nix flake check` passes (treefmt and the link checker included).

## Transition

- Update `README.md` and `AGENTS.md` with the remaining Antigravity, dev-shell, preferences, and probe documentation, then run `nix flake check`.
