---
title: Project install and reconcile write .agents/skills.json
state: rejected
kind: implementation
part-of: antigravity-loads-project-skills
needs: [antigravity-skill-discovery-report]
---

# Project install and reconcile write .agents/skills.json

The reconciler would write `.agents/skills.json`, with one absolute entry per declared skill, through a new `projectSkillsIndex` profile attribute, a lock hash for ownership, and rewrites in the uninstall, reap and purge verbs.

Rejected: the reconciler stays as it is.

- The file exists only because `agy` skips the links in `.agents/skills/`, and the wrapper that adds `--add-dir` is needed anyway; writing the file at launch puts both temporary pieces in one removable program.
- A file written at launch can't go stale between a reconcile and a launch, and a consumer that never starts `agy` never gets it.
- No profile attribute, lock field, verb change or exclude-block change is needed, and nothing waits for the layer split.

`agy-wrapper-in-dev-shell` writes the file from the links in `.agents/skills/` when it starts `agy`.
The evidence is the `skills.json` and `--add-dir` sections of the [discovery report](../../../reports/2026-12-03-antigravity-skill-discovery.md).
