---
name: opt-out-skill
description: Load when testing anti-bloat opt-out flags in skill-checks.toml.
---

# Opt-out skill

## Core invariants

- Always validate serialized schemas against the committed versioned schema file before releasing a package.
- Never silently ignore unknown configuration keys when merging project overrides onto shipped defaults.

See [guide](references/guide.md) and [Antigravity notes](harness/antigravity.md).
