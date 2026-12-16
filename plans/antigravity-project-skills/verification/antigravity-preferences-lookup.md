---
state: proposed
observed-commit: c8d68dc
needs: [agy-wrapper-in-dev-shell]
touches: [README.md]
---

# A skill agy loads from the store finds its preferences file

## Observed state

Preferences lookup was probed on skills in real directories, where `agy` treats "next to" as the parent of the skill's real directory and reads both `<parent>/<skill>.preferences.md` and `.agents/skills/<skill>.preferences.md` (with the project overriding).
Lookup for a skill loaded from a Nix store entry through the `agy` wrapper has not yet been probed end to end or documented in `README.md`.

## Desired state

- For a store-loaded skill, `<store-path>/share/claude-skills/` holds no preferences file, and `.agents/skills/` holds each preference linked by reconcile, so declared preferences are found without changing the reconciler.
- `README.md` notes that the user's personal preferences file beside a personal copy is not read for a project-loaded skill, and points to the aggregate's `preferences` argument.
- Running the preferences probe through the wrapper in a fixture repository with one declared preference reports the store folder as the skill's and reads the canary from `.agents/skills/`.

## Transition

- Run the preferences probe through the `agy` wrapper in a fixture repository with one declared preference and confirm the canary is read from `.agents/skills/`.
- Document the preferences lookup behavior and `preferences` argument note in `README.md`.
