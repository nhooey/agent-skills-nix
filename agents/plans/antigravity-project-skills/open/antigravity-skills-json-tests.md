---
title: Bats checks for the agy wrapper
state: proposed
kind: implementation
part-of: antigravity-loads-project-skills
needs: [agy-wrapper-in-dev-shell, skills-json-exclude-handling]
touches: [tests/checks/agy-wrapper.bats, checks.nix]
---

# Bats checks for the agy wrapper

One suite, `tests/checks/agy-wrapper.bats`, registered in `checks.nix`, on a fixture repository whose `.agents/skills/` holds links to skill folders, with a stub `agy` on `PATH` after the wrapper.

- one `--add-dir <folder>` per skill, sorted, then the caller's arguments byte for byte, spaces and quotes included
- `.agents/skills.json` lists each folder once, sorted; a second run leaves its bytes and mtime unchanged
- a removed link leaves the file without its entry on the next run
- no `.agents/skills/` passes the arguments through and writes no file
- a tracked `skills.json` is kept byte for byte and gets no exclude line
- the exclude line appears once, from the main worktree and a linked one, and a line inside a marked block doesn't count
- from a linked worktree, the wrapper reads and writes that worktree's file
- with no other `agy` on `PATH`, a non-zero exit and one message
- the stub's exit status is the wrapper's

`agy` itself can't run in the Nix sandbox; the end state's check and `agy-loads-store-skills-unaided` are run by hand.
`checks-split-by-layer` moves the suite with the rest when it lands.

## Check

`flake-checks run agy-wrapper` passes, and fails when the wrapper drops its `--add-dir` flags.
