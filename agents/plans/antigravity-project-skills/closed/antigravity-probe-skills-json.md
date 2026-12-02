---
title: "Probe: which skills.json and which entries agy reads"
state: implemented
kind: implementation
part-of: antigravity-loads-project-skills
implemented-by: "agents/reports/2026-12-03-antigravity-skill-discovery.md, section skills.json, by git status and entry shape"
---

# Probe: which skills.json and which entries agy reads

Four scratch repositories hold the same `.agents/skills.json` and differ only in its git status: `json-untracked`, `json-gitignore`, `json-exclude` (`.git/info/exclude`), `json-tracked` (committed).
Its `entries` name, one probe skill each:

| Entry | Shape                                                                     |
| ----- | ------------------------------------------------------------------------- |
| a     | absolute path to a directory of real skill directories                    |
| b     | a directory whose child is a directory symlink                            |
| c     | a real skill directory whose `SKILL.md` is a file symlink                 |
| d     | `<store-path>/share/claude-skills` of one installed skill                 |
| e     | a directory whose child is a symlink into the Nix store                   |
| f     | a path that is itself a symlink to a directory of skills                  |
| g     | repository-relative `.agents/skills`, holding a git-ignored store symlink |
| h     | repository-relative path to an unignored real directory                   |

A fifth repository, `agents-link`, has `.agents` as a symlink to a directory holding the same file.
Each repository gets the listing call of `antigravity-probe-workspace-walk`, with its own `--log-file`.

## Result

An ignored `skills.json` is read.
Every entry outside the repository, a to f, is refused as escaping the workspace root; the relative entry h loads in all four repositories; g's store symlink is skipped.
The table is in the [discovery report](../../../reports/2026-12-03-antigravity-skill-discovery.md).

## Check

The report has a table of 4 git statuses by 8 entries, plus the `agents-link` row, with loaded or skipped in every cell.
