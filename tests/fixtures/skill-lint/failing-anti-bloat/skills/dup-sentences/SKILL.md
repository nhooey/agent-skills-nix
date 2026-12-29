---
name: dup-sentences
description: Load when testing exact cross-layer sentence duplication.
---

# Duplicate sentences

## Core invariants

- Keep every domain rule authoritative in exactly one layer of the skill.
- Always validate serialized schemas against the committed versioned schema file before releasing a package.
- Never silently ignore unknown configuration keys when merging project overrides onto shipped defaults.

See [guide](references/guide.md) for expanded walkthroughs.
