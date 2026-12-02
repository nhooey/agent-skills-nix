---
title: "Probe: where agy looks for a skill's preferences file"
state: implemented
kind: implementation
part-of: antigravity-loads-project-skills
needs: [antigravity-probe-skills-json]
implemented-by: "agents/reports/2026-12-03-antigravity-skill-discovery.md, section The preferences lookup"
---

# Probe: where agy looks for a skill's preferences file

In `json-untracked`, two probes carry the standard "Your preferences" section, one for each shape `antigravity-probe-skills-json` shows loading: entry h, a real directory named by a repository-relative entry, and a real directory in `.agents/skills/`.
Canary files sit at `<entry directory>/<skill>.preferences.md` and `<repository>/.agents/skills/<skill>.preferences.md`.

    cd "$scratch/json-untracked" && agy --print 'Load the skill <entry h probe>, then <real directory probe>, and follow each one'"'"'s "Your preferences" section. For each print: the folder you take as the skill'"'"'s folder, every preferences path you tried, whether it existed, and the Canary value read. Say whether the line starting with an exclamation mark was run for you.' --output-format json --mode plan --print-timeout 180s --log-file "$scratch/prefs.log"

## Result

`agy` takes "next to this skill's folder" as the folder's parent, reads the file there and then the project's, and takes the project's as overriding.
The line opening with an exclamation mark is not run; the model follows the paragraph.
Plan mode allows the reads.
The table is in the [discovery report](../../../reports/2026-12-03-antigravity-skill-discovery.md).

## Check

The report states, for each of the two skills: the folder `agy` takes as the skill's, the paths tried, the canaries read, and whether the command line ran.
