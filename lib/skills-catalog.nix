# Zero-Nix-eval repo-local skill catalog reconciler (`agent-skills-catalog-reconcile`).
# Reads `.agents/skills.yaml` and a pre-built `catalog.json` (v1 schema) to
# atomically reconcile symlinks under `.agents/skills/`, deduplicating against
# `~/.agents/skills/`.
let
  mkProgram = { pkgs }: pkgs.callPackage ../pkgs/skills-catalog-reconcile { };
in
{
  inherit mkProgram;
}
