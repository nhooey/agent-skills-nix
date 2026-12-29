---
name: dup-overlap
description: Load when testing high paraphrased n-gram overlap across layers.
---

# Duplicate overlap

## Core invariants

- Run the deterministic verification pipeline in an isolated temporary directory without modifying tracked source artifacts before tagging any release candidate.
- Export structured diagnostics with explicit failure codes and human readable remediation hints whenever validation detects drift in manifest schemas.

Read [guide](references/guide.md) for details.
