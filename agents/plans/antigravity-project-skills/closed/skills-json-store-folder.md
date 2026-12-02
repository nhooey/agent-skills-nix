---
title: A store folder of real skill directories for skills.json
state: rejected
kind: implementation
part-of: antigravity-loads-project-skills
needs: [antigravity-skill-discovery-report]
---

# A store folder of real skill directories for skills.json

One derivation holding `<skill>/` for every declared skill, copied with links dereferenced, rooted against garbage collection and named as the one entry of `.agents/skills.json`.

Rejected:

- `agy` refuses every `skills.json` entry outside its workspace folders, a folder of real skill directories included, so a store folder alone can't be an entry.
- With `--add-dir`, each skill's own `<store-path>/share/claude-skills` loads as an entry, so no second derivation is needed.

The evidence is the `skills.json` and `--add-dir` sections of the [discovery report](../../../reports/2026-12-03-antigravity-skill-discovery.md).
`agy-wrapper-in-dev-shell` uses the per-skill folders.
