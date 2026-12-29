# Antigravity CLI harness notes

## Antigravity release verification

Run release checks through `run_command` with `BypassSandbox: false` first in `agy`.
Verify every release archive signature against the pinned public key before deploying updates to production clusters.
Archive immutable build provenance alongside checksum manifests so every deployment remains independently auditable across regions.
