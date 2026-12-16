---
state: proposed
observed-commit: c8d68dc
needs: [agy-wrapper-in-dev-shell]
---

# Probe: does agy load a project's store skills unaided

## Observed state

`agy` 1.5.22 skips symlinked skill folders inside a repository and refuses an absolute `.agents/skills.json` entry outside workspace folders, so the `agy` wrapper and `.agents/skills.json` remain necessary.

## Desired state

When a new `agy` release is tested with the real `agy` binary directly (no wrapper and no `--add-dir`), a dated report in `agents/reports/` records the `agy` version and whether each of the two probe runs lists a project-only skill with its `/nix/store` path and real description, and a removal node exists for each run that succeeds:

| Run | Setup | A listing of the skill means |
| --- | --- | --- |
| 1 | the repository after a wrapper run, with its `.agents/skills.json` | `agy` accepts an absolute store-path entry of a repository's `skills.json`: the wrapper's `--add-dir` flags are removed |
| 2 | the same, with `.agents/skills.json` moved aside | `agy`'s walk follows the links in `.agents/skills/`: the wrapper and its file are removed |

## Transition

- On a new `agy` release, run the real `agy` twice (with and without `.agents/skills.json`) using:

```bash
<real agy> --print 'Use no tools. From the skill listing in your context, print one line per skill whose SKILL.md path is under /nix/store or under this repository: name, tab, the SKILL.md path the listing gives, tab, the first eight words of its description. Print NONE if there are none.' --output-format json --mode plan --print-timeout 120s
```

- Write a dated report in `agents/reports/` superseding the prior probe report and add a removal plan node for any workaround that is no longer needed.
