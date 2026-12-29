---
name: layered-ok
description: Load when testing clean multi-layer skills and vendor harnesses.
---

# Layered ok

Router skill demonstrating clean separation across layers.

## Core invariants

- Keep shared domain policies concise in `SKILL.md` and reserve deep procedures for `references/guide.md`.
- Keep each `harness/<vendor>.md` focused strictly on vendor-specific tools, hooks, and runtime flags.

## Topics

| Topic | Reference |
| --- | --- |
| Deep procedure | [guide](references/guide.md) |

## Harness companions

- [Antigravity](harness/antigravity.md)
- [Claude Code](harness/claude-code.md)
- [Codex](harness/codex.md)
- [OpenCode](harness/opencode.md)
