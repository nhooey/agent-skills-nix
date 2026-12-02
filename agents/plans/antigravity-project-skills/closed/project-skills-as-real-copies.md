---
title: Project skills as real copies in .agents/skills
state: rejected
kind: implementation
part-of: antigravity-loads-project-skills
---

# Project skills as real copies in .agents/skills

A project reconcile copies each skill, links dereferenced, to `.agents/skills/<name>/` in place of the link into the store, with no `skills.json`.
`agy`'s walk of the repository loads a real directory there, ignored by git or not, so this needs no flag and no wrapper.

Rejected: a project's skills stay links into the Nix store.

- A copy is a second version of the skill in every checkout, which can be edited or go stale, and which the store path, the sentinel and the GC root no longer describe.
- Every other harness would read the copies too, to work around one harness's loader.
- `agy` loads the store path itself when its folder is added with `--add-dir`, which `agy-wrapper-in-dev-shell` does.

The evidence is the workspace-walk and `--add-dir` sections of the [discovery report](../../../reports/2026-12-03-antigravity-skill-discovery.md).
