---
title: The wrapper lists skills.json in info/exclude
state: proposed
kind: implementation
part-of: antigravity-loads-project-skills
needs: [agy-wrapper-in-dev-shell]
touches: [scripts/agy.bash, tests/checks/agy-wrapper.bats]
---

# The wrapper lists skills.json in info/exclude

`agy` reads a `skills.json` git ignores, so the file the wrapper writes can be excluded.

The wrapper adds `/.agents/skills.json` once to `<git-common-dir>/info/exclude`, outside any marked block, so the line is the same from every linked worktree and the reconciler's block keeps its wording.
A line already present outside a block is not added again, and one inside a marked block doesn't count.
A `skills.json` git tracks gets no line, so git still shows it.
The README's sample `.gitignore` for consumers gains no line; `info/exclude` covers it.

**Temporary:** the line stays in `info/exclude` when the wrapper goes; it is harmless, and a project may delete it.

## Check

After the wrapper runs in a fixture repository and in a linked worktree of it: `git check-ignore --verbose .agents/skills.json` names `info/exclude`, the line appears once, and `git status --porcelain` is empty.
With a committed `skills.json`: the file is byte-identical and no line is added.
