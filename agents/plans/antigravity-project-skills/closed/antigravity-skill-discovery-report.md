---
title: Report on agy's skill discovery, with the routes that load a project's skills
state: implemented
kind: implementation
part-of: antigravity-loads-project-skills
needs: [antigravity-probe-workspace-walk, antigravity-probe-skills-json, antigravity-probe-preferences-lookup]
implemented-by: agents/reports/2026-12-03-antigravity-skill-discovery.md
---

# Report on agy's skill discovery, with the routes that load a project's skills

[`agents/reports/2026-12-03-antigravity-skill-discovery.md`](../../../reports/2026-12-03-antigravity-skill-discovery.md) records the three probes' tables, the calls made after them with `--add-dir`, a user-level `skills.json` and another configuration root, the `agy` version, and what the results allow:

| Layout                                                                              | Result                                                              |
| ----------------------------------------------------------------------------------- | ------------------------------------------------------------------- |
| one repository-relative entry, `.agents/skills`, holding the store links            | fails: a symlinked skill folder is skipped                          |
| one absolute entry per installed skill, `<store-path>/share/claude-skills`          | fails alone: refused as escaping the workspace root                 |
| the same entries, with `--add-dir` naming each entry's folder                       | loads, at the skill's store path                                    |
| the same entries, with one `--add-dir /nix/store`                                   | loads; the whole store becomes a workspace folder                   |
| one entry, a store folder of real skill directories                                 | fails alone, as any path outside the repository does                |
| real copies in `.agents/skills/`, no `skills.json`                                  | fits: a real directory in the walk loads                            |
| real copies in another folder of the repository, named by a relative entry          | fits: a relative entry naming a real directory loads                |

An ignored `skills.json` is read, so the file can be flake-written and excluded from git.
The report names no path under a home directory: a scratch path is written as `$scratch/...` and a store path as `<store-path>/...`.

## Check

The report exists with `state: current` and `as-of`, every probe table is filled, and each layout row says whether it loads.
