---
title: A skill agy loads from the store finds its preferences file
state: proposed
kind: implementation
part-of: antigravity-loads-project-skills
needs: [antigravity-probe-preferences-lookup, agy-wrapper-in-dev-shell]
touches: [README.md]
---

# A skill agy loads from the store finds its preferences file

A skill's "Your preferences" paragraph names two files: `<skill>.preferences.md` next to the skill's folder, then `.agents/skills/<skill>.preferences.md` in the project.
`agy` takes "next to" as the parent of the skill's real directory and reads both, the project's overriding.

- **The first path** is `<store-path>/share/claude-skills/`, which holds no preferences file.
- **The second path** is the project's `.agents/skills/`, where reconcile already links each declared preference, so a declared preference is found with no change to the reconciler.
- **The user's own file** beside a personal copy is not read for a project-loaded skill, as with any harness's project copy; the README says so and points to the aggregate's `preferences` argument.

The lookup was probed on skills in real directories; a skill loaded from a store entry through the wrapper is what this node's check adds.

## Check

The preferences probe call, run through the wrapper in a fixture repository with one declared preference, reports the store folder as the skill's, and that preference's canary read from `.agents/skills/`.
