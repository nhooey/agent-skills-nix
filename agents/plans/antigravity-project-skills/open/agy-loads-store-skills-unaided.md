---
title: "Probe: does agy load a project's store skills unaided"
state: proposed
kind: implementation
part-of: antigravity-loads-project-skills
needs: [agy-wrapper-in-dev-shell]
---

# Probe: does agy load a project's store skills unaided

The wrapper and `.agents/skills.json` exist only because of two things `agy` 1.5.22 does in a repository.
This probe, run by hand on a new `agy` release, tells when either has stopped.

In a repository the wrapper has run in, with the real `agy` named by its full path, so no wrapper and no `--add-dir`:

    <real agy> --print 'Use no tools. From the skill listing in your context, print one line per skill whose SKILL.md path is under /nix/store or under this repository: name, tab, the SKILL.md path the listing gives, tab, the first eight words of its description. Print NONE if there are none.' --output-format json --mode plan --print-timeout 120s

It runs twice, on a skill only the project installs:

| Run | Setup                                                    | A listing of the skill means                                                                                           |
| --- | -------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| 1   | the repository after a wrapper run, with its `.agents/skills.json` | `agy` accepts an absolute store-path entry of a repository's `skills.json`: the wrapper's `--add-dir` flags are removed |
| 2   | the same, with `.agents/skills.json` moved aside         | `agy`'s walk follows the links in `.agents/skills/`: the wrapper and its file are removed                              |

A skill counts as listed only with its path and the opening words of its real description.
Each run of the probe is a dated report in `agents/reports/`, naming the `agy` version, that supersedes the one before.
A removal is a node of its own, written when a run calls for it.

## Check

A report for the `agy` version at hand gives listed or not listed for both runs, and a removal node exists for each run that listed the skill.
