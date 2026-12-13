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

      # Internal helpers — used here to expose a top-level `reap` app that
      # works without any embedded skill set (pure cleanup tool).
      internal = import ./lib/internal.nix { inherit nixpkgs; };
      inherit (import ./lib/constants.nix) name legacyName;

      # The flake-parts pieces that make up the devshell-skills bundle:
      # agent-skills-nix's OWN devshell flakeModule, the local dev-shell
      # module, and the shared skill checks, which every skill repository
      # gets through this bundle. Defined ONCE here and referenced in BOTH the
      # exported bundle (flake.flakeModules.devshellSkills) and the dogfood
      # `imports` below, so the two sites can never drift apart silently.
      devshellSkillsModule = [
        inputs.devshell.flakeModule
        ./lib/devshell-skills-flake-module.nix
        ./lib/skill-checks-flake-module.nix
      ];
    in
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = import systems;

      # Partition development-only outputs (`checks`, `devShells`, `formatter`)
      # into `./dev`, keeping `treefmt-nix`, `document-skills`, and
      # `declarative-plans` out of the root `flake.lock` for downstream
      # consumers. We spread `devshellSkillsModule` DIRECTLY into the `dev`
      # partition rather than importing `self.flakeModules.devshellSkills`
      # (referencing `self`'s outputs from inside `imports` would recurse).
      # Both this dogfood site and the exported bundle reference the one
      # `devshellSkillsModule` binding above, so they can't drift apart.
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

      # System-independent outputs: the library, the activation modules, and
      # the flake-parts dev-shell module consumers import in place of
      # writing the devshell wiring themselves (see
      # lib/devshell-skills-flake-module.nix).
      flake = {
        lib = flakeLib;
        homeManagerModules.default = import ./home-manager-module.nix { inherit self nixpkgs; };
        homeManagerModules.skills-catalog = ./home-manager-skills-catalog-module.nix;
        darwinModules.default = import ./darwin-module.nix { inherit self nixpkgs; };

        # The exposed module bundles agent-skills-nix's OWN devshell
        # flakeModule, so a consumer needs no `devshell` input of their own —
        # importing this one module is enough, and the devshell version is
        # pinned to agent-skills-nix's lock. (This repo can't import this
        # bundle to dogfood — see the `imports` comment above on the
        # self-reference cycle — so it spreads the same `devshellSkillsModule`
        # binding directly. Both sites share that one binding so they can't
        # drift.)
        flakeModules.devshellSkills = {
          imports = devshellSkillsModule;
        };
        flakeModules.default = self.flakeModules.devshellSkills;
        # The shared skill checks alone, for a skill flake that wires its own
        # dev shell.
        flakeModules.skillChecks = ./lib/skill-checks-flake-module.nix;
      };

      perSystem =
        { pkgs, system, ... }:
        let
          reapApp = internal.mkReap system {
            appName = name;
            inherit (flakeLib) provenance;
            profile = internal.resolveAgentProfile "claude-code";
          };

          # Read-only GC-root audit of any scope, with no embedded skill set:
          #   nix run github:nhooey/agent-skills-nix#check -- --scope=personal
          checkApp = internal.mkCheck system {
            appName = name;
            profile = internal.resolveAgentProfile "claude-code";
          };

          # Every target's GC roots at once: lists, or with --delete removes,
          # the roots of install targets that are gone:
          #   nix run github:nhooey/agent-skills-nix#prune-gc-roots
          pruneGcRootsApp = internal.mkPruneGcRoots system {
            appName = name;
            profile = internal.resolveAgentProfile "claude-code";
          };

          # Lineage-wide teardown, exposed here (like reap) so it runs
          # transiently with no embedded skill set:
          #   nix run github:nhooey/agent-skills-nix#purge -- --scope=personal
          # clears every agent-skills-nix-managed skill from a scope even after
          # the hooks that installed them are gone.
          purgeApp = internal.mkPurge system {
            appName = name;
            inherit (flakeLib) provenance;
            profile = internal.resolveAgentProfile "claude-code";
          };

          # Consumer scaffolder. Carries no skill set — it writes the dev-shell
          # skills boilerplate that CAN'T live in the lib (flake `inputs` must
          # be static literals) into whatever repo it's run from:
          #   nix run github:nhooey/agent-skills-nix#init
          initApp = internal.mkInit system {
            inherit (flakeLib) provenance;
          };

          # The `agent-skills-nix` command (apply / sync-project), exposed as
          # a package and an app so both of these work:
          #   nix run github:nhooey/agent-skills-nix#agent-skills-nix -- apply
          #   nix profile install github:nhooey/agent-skills-nix#agent-skills-nix
          cli = internal.mkCli system {
            inherit (flakeLib) provenance;
            profile = internal.resolveAgentProfile "claude-code";
          };

          cliApp = {
            type = "app";
            program = "${cli}/bin/${name}";
            meta.description = cli.meta.description;
          };

          # The repository's own tools (scripts/), used for `packages.agy`.
          tools = import ./scripts { inherit pkgs; };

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
          # Route the two root-level cleanup apps through the same
          # `mkAppSuite` the lib's builders use, so they carry the shared
          # per-verb `meta.description` instead of reporting "no description"
          # in `nix flake show`.
          apps =
            internal.mkAppSuite {
              inherit name;
              programs = {
                reap = reapApp;
                check = checkApp;
                prune-gc-roots = pruneGcRootsApp;
                purge = purgeApp;
                init = initApp;
              };
            }
            // {
              ${name} = cliApp;
              # Legacy alias of the `agent-skills-nix` app.
              ${legacyName} = cliApp;
              skill-budget-check = skillBudgetCheckApp;
              skill-lock-check = skillLockCheckApp;
              skill-lint = skillLintApp;
              skill-preferences-check = skillPreferencesCheckApp;
              skills-catalog-reconcile = skillsCatalogReconcileApp;
              reconcile = reconcileFetchApp;
            };

          packages.${name} = cli;
          # Legacy alias of the `agent-skills-nix` package.
          packages.${legacyName} = cli;
          packages.skill-budget-check = skillBudgetCheck;
          packages.skill-lock-check = skillLockCheck;
          packages.skill-lint = skillLint;
          packages.skill-preferences-check = skillPreferencesCheck;
          packages.skills-catalog-reconcile = skillsCatalogReconcile;

          # Temporary: `agy` with the project's Nix-store skills; see
          # scripts/agy.bash.
          packages.agy = tools.agy;
        };
    };
}
