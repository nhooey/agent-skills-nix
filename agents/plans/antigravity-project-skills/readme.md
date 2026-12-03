# Antigravity project skills

This plan makes Antigravity (`agy`) load a repository's Nix-store project skills without copying them into the checkout, through a temporary `agy` wrapper and `.agents/skills.json`.

- `wrapper/` covers the `agy` wrapper package, its dev-shell integration, `info/exclude` handling, and bats tests.
- `verification/` covers preferences lookup verification, documentation, and the release probe that determines when the wrapper can be retired.
