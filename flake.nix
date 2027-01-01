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

    agent-harness-specs = {
      url = "github:nhooey/agent-harness-specs";
      inputs = {
        flake-parts.follows = "flake-parts";
        nixpkgs.follows = "nixpkgs";
        systems.follows = "systems";
      };
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-parts,
      ...
    }@inputs:
    let
      # `self` plumbed in so lib can bake provenance (upstreamUrl, rev,
      # narHash, dirty) into each skill's sentinel without callers having to.
      flakeLib = import ./lib { inherit self; };
    in
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = flakeLib.defaultSystems;

      # Partition development-only outputs (`checks`, `devShells`, `formatter`)
      # into `./dev`, keeping `devshell`, `treefmt-nix`, `nix-dev-modules`,
      # `document-skills`, and `declarative-plans` out of the root `flake.lock`
      # for downstream consumers.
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
            ./lib/skill-checks-flake-module.nix
          ];
        };
      };

      # System-independent outputs: the library, the Home Manager and
      # nix-darwin modules, and the shared skill checks flake-parts module.
      flake = {
        lib = flakeLib;
        homeManagerModules.default = import ./modules/home-manager { inherit self nixpkgs; };
        homeManagerModules.skills-catalog = ./modules/home-manager/skills-catalog.nix;
        darwinModules.default = import ./modules/darwin { inherit self nixpkgs; };

        # The shared skill checks for skill repositories.
        flakeModules.skillChecks = ./lib/skill-checks-flake-module.nix;

        # Minimal pure-nixpkgs skill repository flake template.
        templates = rec {
          skill-repo = {
            path = ./templates/skill-repo;
            description = "Minimal pure-nixpkgs skill repository built with lib.mkSkillRepoFlake";
          };
          default = skill-repo;
        };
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
          skillsCatalogReconcile = pkgs.callPackage ./pkgs/skills-catalog-reconcile { };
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
          skillChecksSet = import ./lib/skill-checks.nix { inherit pkgs; };
          skillLint = skillChecksSet.programs.skill-lint;
          skillLintApp = {
            type = "app";
            program = "${skillLint}/bin/skill-lint";
            meta.description = skillLint.meta.description;
          };

          # Pure-nixpkgs mechanical skill checks exposed as packages and apps.
          skillShippedLinksCheck = skillChecksSet.programs.skill-shipped-links;
          skillScriptsCheck = skillChecksSet.programs.skill-scripts;
          skillPublicLeakCheck = skillChecksSet.programs.skill-public-leak;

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
            skill-shipped-links-check = {
              type = "app";
              program = "${skillShippedLinksCheck}/bin/skill-shipped-links-check";
              meta.description = skillShippedLinksCheck.meta.description;
            };
            skill-scripts-check = {
              type = "app";
              program = "${skillScriptsCheck}/bin/skill-scripts-check";
              meta.description = skillScriptsCheck.meta.description;
            };
            skill-public-leak-check = {
              type = "app";
              program = "${skillPublicLeakCheck}/bin/skill-public-leak-check";
              meta.description = skillPublicLeakCheck.meta.description;
            };
            skill-preferences-check = skillPreferencesCheckApp;
            skills-catalog-reconcile = skillsCatalogReconcileApp;
            reconcile = reconcileFetchApp;
          };

          packages.skill-budget-check = skillBudgetCheck;
          packages.skill-lock-check = skillLockCheck;
          packages.skill-lint = skillLint;
          packages.skill-shipped-links-check = skillShippedLinksCheck;
          packages.skill-scripts-check = skillScriptsCheck;
          packages.skill-public-leak-check = skillPublicLeakCheck;
          packages.skill-preferences-check = skillPreferencesCheck;
          packages.skills-catalog-reconcile = skillsCatalogReconcile;
        };
    };
}
