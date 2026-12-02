---
title: "Probe: what makes agy's workspace walk skip a skill"
state: implemented
kind: implementation
part-of: antigravity-loads-project-skills
implemented-by: "agents/reports/2026-12-03-antigravity-skill-discovery.md, section The workspace walk"
---

# Probe: what makes agy's workspace walk skip a skill

A user-level skills folder of store symlinks loads, while the same links under a project's `.agents/skills/`, ignored by git, do not.
The cause is one of: a directory symlink, `.gitignore`, `info/exclude`, a store target.

In a scratch repository `walk`, `.agents/skills/` holds 9 probe skills, each with a unique name and a random canary in its description:
{real directory, symlink to a scratch directory outside the repository, symlink into the Nix store} x {not ignored, ignored by `.gitignore`, listed only in `.git/info/exclude`}.

    cd "$scratch/walk" && agy --print 'Use no tools. From the skill listing in your context, print one line per skill whose name starts with "probe-": name, tab, the SKILL.md path the listing gives, tab, the canary in its description. Print NONE if there are none.' --output-format json --mode plan --print-timeout 120s --log-file "$scratch/walk.log"

- A store-backed probe links to the store path of a skill already installed that the user level does not hold, matched by the path the listing reports; nothing is added to the store.
- `--disable-slash-commands` is never passed: it turns skill expansion off.
- Nothing outside `$scratch` is written, apart from the conversation `agy` saves.

## Result

The symlink is the cause: every real directory loads and every symlinked folder is skipped, in all three ignore states.
The table is in the [discovery report](../../../reports/2026-12-03-antigravity-skill-discovery.md).

## Check

The report's table has loaded or skipped for each probe, each backed by the call's JSON output, canaries matching.
