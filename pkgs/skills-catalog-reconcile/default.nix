# Zero-Nix-eval repo-local skill catalog reconciler (`agent-skills-catalog-reconcile`).
# Reads `.agents/skills.yaml` and a pre-built `catalog.json` (v1 schema) to
# atomically reconcile symlinks under `.agents/skills/`, deduplicating against
# `~/.agents/skills/`.
{
  lib,
  rustPlatform,
  git,
}:
rustPlatform.buildRustPackage {
  pname = "agent-skills-catalog-reconcile";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./Cargo.toml
      ./Cargo.lock
      ./src
      ./tests
    ];
  };

  cargoLock.lockFile = ./Cargo.lock;

  nativeCheckInputs = [ git ];

  meta = {
    description = "Reconcile repo-local .agents/skills/ from .agents/skills.yaml against a pre-built skill catalog.";
    mainProgram = "agent-skills-catalog-reconcile";
  };
}
