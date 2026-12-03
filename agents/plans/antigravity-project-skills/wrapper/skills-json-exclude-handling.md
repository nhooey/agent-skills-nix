---
state: implemented
observed-commit: c8d68dc
touches: [scripts/agy.bash, tests/checks/agy-wrapper.bats]
---

# The wrapper lists skills.json in info/exclude

## Observed state

PR #88 (`710edb4`) implemented `/.agents/skills.json` exclusion in `scripts/agy.bash` and covered it in `tests/checks/agy-wrapper.bats`, adding the line once to `<git-common-dir>/info/exclude` outside any marked block and skipping tracked `skills.json` files.

## Desired state

- The wrapper adds `/.agents/skills.json` once to `<git-common-dir>/info/exclude`, outside any marked block, so every linked worktree shares it and the reconciler's block keeps its wording.
- An existing line outside a block is not duplicated, a line inside a marked block does not count, and a git-tracked `skills.json` gets no exclude line.
- Consumer `.gitignore` templates need no entry because `info/exclude` covers it.
- After running in a repository and a linked worktree, `git check-ignore --verbose .agents/skills.json` names `info/exclude`, the line appears once, and `git status --porcelain` is empty.
