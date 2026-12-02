---
title: README documents Antigravity and the agy wrapper
state: proposed
kind: implementation
part-of: antigravity-loads-project-skills
needs: [skills-json-exclude-handling, agy-wrapper-in-dev-shell, antigravity-preferences-lookup]
touches: [README.md, AGENTS.md]
---

# README documents Antigravity and the agy wrapper

- "Targeting other agents": Antigravity loading the project's store skills through the `agy` wrapper, which writes `.agents/skills.json` and adds `--add-dir` for each skill's folder.
- "Install scope": that `.agents/skills/<name>` stays a link into the store, that `.agents` must be a real directory for `agy` to walk it, and that a committed `skills.json` is left as it is.
- The wrapper's own section: `packages.agy`, how a dev shell gets it, that it acts only on an `agy` started through it, and that each skill's store folder becomes a workspace folder.
- That the wrapper and the file are temporary, and the probe that tells when each can go.
- The preferences note from `antigravity-preferences-lookup`.
- A link to the discovery report.

## Check

`check` passes (treefmt and the link checker included), and each of the README's sections above names `skills.json` or the wrapper.
