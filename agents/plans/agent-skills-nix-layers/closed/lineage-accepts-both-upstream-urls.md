---
title: The lineage check accepts the old and the new upstream URL
state: implemented
kind: implementation
part-of: agent-skills-nix-layers
implemented-by: branch lineage-accepts-both-upstream-urls
touches: [lib/default.nix, lib/internal.nix, lib/bash/ownership.bash, lib/bash/lineage-sweep.bash, lib/bash/reconcile.sh, lib/bash/uninstall.sh, lib/bash/project-layout.bash, checks.nix, tests/checks/lineage-former-upstream-urls.bats]
---

# The lineage check accepts the old and the new upstream URL

Every built skill's sentinel records `managedBy`, the lineage's `upstreamUrl`, and `is_ours_live` in `lib/bash/ownership.bash` calls an installed entry this lineage's only when that value equals the verb's `upstream_url`.
A new `upstreamUrl` alone would turn every skill installed before the rename into a stranger: reconcile would stop replacing it, and reap, purge and uninstall would skip it.

- **`provenance.formerUpstreamUrls`:** a list in `lib/default.nix`, holding `github:nhooey/agent-skill-flake`.
- **The verbs** get it beside `upstream_url`, as `former_upstream_urls`, a bash array.
- **`is_ours_live`** is true when `managedBy` is `upstream_url` or one of the former ones.
- **Messages** that print `managedBy=` print the current URL.
- **A reconcile** of an entry recorded under a former URL rewrites it from the declared skill, so its sentinel then holds the current URL; nothing else migrates it.
- **A fork** that set its own `upstreamUrl` gives an empty list and behaves as before.

## Check

A bats suite installs the alpha and beta fixture with `upstreamUrl` set to the former URL, then runs each verb built with the new one:

- reconcile reports both skills as replaced, not as unmanaged, and their sentinels then hold the new URL;
- `purge --yes` removes both, and `uninstall` removes one without the `not managed by` line;
- an entry whose `managedBy` is a third URL is left alone by all three.
