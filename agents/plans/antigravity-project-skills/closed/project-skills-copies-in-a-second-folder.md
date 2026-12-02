---
title: Project skills as real copies in a second folder named by skills.json
state: rejected
kind: implementation
part-of: antigravity-loads-project-skills
---

# Project skills as real copies in a second folder named by skills.json

A project reconcile keeps `.agents/skills/<name>` as links for the other harnesses, copies each skill, links dereferenced, to `.agents/agent-skills-nix/skills/<name>/`, and names that folder with one repository-relative entry of `.agents/skills.json`.
`agy` loads a relative entry naming a real directory, so this needs no flag and no wrapper.

Rejected: a project's skills stay links into the Nix store.

- The copies are a second version of each skill in every checkout, beside the links, that can be edited or go stale.
- `agy` loads the store path itself when its folder is added with `--add-dir`, which `agy-wrapper-in-dev-shell` does.

The evidence is entry h and the `--add-dir` section of the [discovery report](../../../reports/2026-12-03-antigravity-skill-discovery.md).
