{
  description = "agent-skills-nix: lib.mkSkillFlake + lib.mkAllSkillsFlake for building Claude Code skill flakes";

  inputs = {
    # Pinned to the rolling `nixos-unstable` branch for recent toolchains;
    # the rev lives in flake.lock. Moving to a stable `nixos-XX.YY` branch
    # would be a deliberate project decision, not a routine `nix flake update`.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };

    systems.url = "github:nix-systems/default";

    devshell = {
      url = "github:numtide/devshell";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-parts,
      systems,
      ...
    }@inputs:
    let
      # `self` plumbed in so lib can bake provenance (upstreamUrl, rev,
      # narHash, dirty) into each skill's sentinel without callers having to.
      flakeLib = import ./lib { inherit self; };
    in
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = import systems;

      # Partition development-only outputs (`checks`, `devShells`, `formatter`)
      # into `./dev`, keeping `treefmt-nix`, `document-skills`, and
      # `declarative-plans` out of the root `flake.lock` for downstream
      # consumers.
      imports = [
        inputs.flake-parts.flakeModules.partitions
      ];

      partitionedAttrs = {
        checks = "dev";
        devShells = "dev";
        formatter = "dev";
      };

      partitions.dev = {
        extraInputsFlake = ./dev;
        module = {
          imports = [
            ./dev/flake-module.nix
            inputs.devshell.flakeModule
            ./lib/skill-checks-flake-module.nix
          ];
        };
      };

      # System-independent outputs: the library, the Home Manager and
      # nix-darwin modules, and the shared skill checks flake-parts module.
      flake = {
        lib = flakeLib;
        homeManagerModules.default = import ./home-manager-module.nix { inherit self nixpkgs; };
        homeManagerModules.skills-catalog = ./home-manager-skills-catalog-module.nix;
        darwinModules.default = import ./darwin-module.nix { inherit self nixpkgs; };

        # The shared skill checks for skill repositories.
        flakeModules.skillChecks = ./lib/skill-checks-flake-module.nix;
      };

      perSystem =
        { pkgs, ... }:
        let
          # Startup customization token budget checker, exposed as both a
          # package and an app.
          skillBudgetCheck = (import ./lib/skill-budget.nix).mkProgram { inherit pkgs; };
          skillBudgetCheckApp = {
            type = "app";
            program = "${skillBudgetCheck}/bin/skill-budget-check";
            meta.description = skillBudgetCheck.meta.description;
          };

          # Flake lock skill deduplication checker, exposed as both a package
          # and an app.
          skillLockCheck = (import ./lib/skill-lock.nix).mkProgram { inherit pkgs; };
          skillLockCheckApp = {
            type = "app";
            program = "${skillLockCheck}/bin/skill-lock-check";
            meta.description = skillLockCheck.meta.description;
          };

          # Zero-Nix-eval repo-local skill catalog reconciler.
          skillsCatalogReconcile = (import ./lib/skills-catalog.nix).mkProgram { inherit pkgs; };
          skillsCatalogReconcileApp = {
            type = "app";
            program = "${skillsCatalogReconcile}/bin/agent-skills-catalog-reconcile";
            meta.description = skillsCatalogReconcile.meta.description;
          };
          reconcileFetchApp = {
            type = "app";
            program = "${skillsCatalogReconcile}/bin/agent-skills-catalog-reconcile-fetch";
            meta.description = "Fetch (if needed) and reconcile repo-local .agents/skills/ from .agents/skills.yaml.";
          };

          # Unified skill linter (`Related skills` completeness and preference schemas).
          skillLint = (import ./lib/skill-checks.nix { inherit pkgs; }).programs.skill-lint;
          skillLintApp = {
            type = "app";
            program = "${skillLint}/bin/skill-lint";
            meta.description = skillLint.meta.description;
          };

          # Skill preferences resolver and schema validator against active skills.
          skillPreferencesCheck = (import ./lib/skill-preferences.nix).mkProgram { inherit pkgs; };
          skillPreferencesCheckApp = {
            type = "app";
            program = "${skillPreferencesCheck}/bin/skill-preferences-check";
            meta.description = skillPreferencesCheck.meta.description;
          };
        in
        {
          apps = {
            skill-budget-check = skillBudgetCheckApp;
            skill-lock-check = skillLockCheckApp;
            skill-lint = skillLintApp;
            skill-preferences-check = skillPreferencesCheckApp;
            skills-catalog-reconcile = skillsCatalogReconcileApp;
            reconcile = reconcileFetchApp;
          };

          packages.skill-budget-check = skillBudgetCheck;
          packages.skill-lock-check = skillLockCheck;
          packages.skill-lint = skillLint;
          packages.skill-preferences-check = skillPreferencesCheck;
          packages.skills-catalog-reconcile = skillsCatalogReconcile;
        };
    };
}
