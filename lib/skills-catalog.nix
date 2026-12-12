# Zero-Nix-eval repo-local skill catalog reconciler (`agent-skills-catalog-reconcile`).
# Reads `.agents/skills.yaml` and a pre-built `catalog.json` (v1 schema) to
# atomically reconcile symlinks under `.agents/skills/`, deduplicating against
# `~/.agents/skills/`.
let
  mkProgram =
    { pkgs }:
    let
      inherit (pkgs) lib;
      crateRoot = ../tools/skills-catalog-reconcile;
    in
    pkgs.rustPlatform.buildRustPackage {
      pname = "agent-skills-catalog-reconcile";
      version = "0.1.0";

      src = lib.fileset.toSource {
        root = crateRoot;
        fileset = lib.fileset.unions [
          (crateRoot + "/Cargo.toml")
          (crateRoot + "/Cargo.lock")
          (crateRoot + "/src")
          (crateRoot + "/tests")
        ];
      };

      cargoLock.lockFile = crateRoot + "/Cargo.lock";

      nativeCheckInputs = [ pkgs.git ];

      meta = {
        description = "Reconcile repo-local .agents/skills/ from .agents/skills.yaml against a pre-built skill catalog.";
        mainProgram = "agent-skills-catalog-reconcile";
      };
    };
in
{
  inherit mkProgram;
}
