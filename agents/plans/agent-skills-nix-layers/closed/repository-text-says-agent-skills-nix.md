---
title: The repository's own text says agent-skills-nix
state: implemented
kind: implementation
part-of: agent-skills-nix-layers
needs: [lineage-accepts-both-upstream-urls]
implemented-by: branch repository-text-says-agent-skills-nix
touches: [README.md, AGENTS.md, flake.nix, lib/default.nix, lib/bash/init.sh, lib/templates/skills-devshell-flake.nix, skills-devshell/flake.nix]
---

# The repository's own text says agent-skills-nix

The text that names the repository, as opposed to an identifier a consumer or an installed file depends on:

- **`README.md`:** the title, the prose, every `github:nhooey/agent-skill-flake` URL and every `inputs.agent-skill-flake` example, which becomes `inputs.agent-skills-nix`.
- **`AGENTS.md`:** the title and the description of the layout.
- **`flake.nix`:** `description`, and the `nix run github:nhooey/...#<app>` lines in its comments.
- **`lib/default.nix`:** `upstreamUrl = "github:nhooey/agent-skills-nix"`, which `init` writes into a consumer's scaffold and every newly built skill records as `managedBy`.
- **The scaffold:** `lib/templates/skills-devshell-flake.nix` and the input line `init.sh` prints name the input `agent-skills-nix`.
- **`skills-devshell/flake.nix`:** this repository's own sub-flake takes the input under the new name.
- **Comments** in `lib/` and `tests/` that name the project in prose.

Identifiers are left to `identifiers-move-to-agent-skills-nix`: option namespaces, the command, environment variables, file names on disk and app names.
GitHub redirects the old URL after the rename, so this node can land before or after it.

## Check

- `nix eval --raw .#lib.upstreamUrl` prints `github:nhooey/agent-skills-nix`.
- `grep --count 'agent-skill-flake' README.md AGENTS.md` counts only the lines that name an identifier `identifiers-move-to-agent-skills-nix` lists, or the old lineage URL in the section on installs made before the rename.
- `nix flake check` passes, the `init-scaffolds` suite included.
