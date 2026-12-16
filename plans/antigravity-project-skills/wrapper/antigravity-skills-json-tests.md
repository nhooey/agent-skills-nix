---
state: implemented
observed-commit: c8d68dc
needs: [skills-json-exclude-handling]
touches: [tests/checks/agy-wrapper.bats, checks.nix]
---

# Bats checks for the agy wrapper

## Observed state

PR #88 (`710edb4`) added `tests/checks/agy-wrapper.bats` and registered the `agy-wrapper` check in `checks.nix`, and PR #90 (`abe2aa7`) added tests for `nix-devshell-cached-exports --exec` delegation.

## Desired state

One suite, `tests/checks/agy-wrapper.bats`, registered in `checks.nix`, verifies the `agy` wrapper against a stub `agy` on `PATH`:

- one `--add-dir <folder>` per skill, sorted, then the caller's arguments byte for byte, spaces and quotes included;
- `.agents/skills.json` lists each folder once, sorted, and a second run leaves its bytes and mtime unchanged;
- a removed link leaves the file without its entry on the next run;
- no `.agents/skills/` passes arguments through and writes no file;
- a tracked `skills.json` is kept byte for byte and gets no exclude line;
- the exclude line appears once from the main worktree and a linked one, and a line inside a marked block does not count;
- from a linked worktree, the wrapper reads and writes that worktree's file;
- with no other `agy` on `PATH`, the wrapper exits non-zero with one message;
- the stub's exit status is the wrapper's.

`agy` itself cannot run in the Nix sandbox; the end state's check and `agy-loads-store-skills-unaided` are run by hand.
`checks-split-by-layer` moves the suite with the rest when it lands.
