{
  inputs,
  self,
  ...
}:
let
  inherit (import ../lib/constants.nix) name;
in
{
  imports = [
    inputs.devshell.flakeModule
    inputs.treefmt-nix.flakeModule
    inputs.nix-dev-modules.flakeModules.default
  ];

  perSystem =
    { pkgs, system, ... }:
    let
      # bats + the assertion/file/support helper libraries — the same set
      # tests/default.nix builds, so contributors can run the suite by hand.
      batsWith = pkgs.bats.withLibraries (p: [
        p.bats-support
        p.bats-assert
        p.bats-file
      ]);

      # Uses the caller's nix rather than pinning one, so it talks to the same
      # daemon and store as the rest of the shell.
      flakeChecks = pkgs.writeShellApplication {
        name = "flake-checks";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.git
          pkgs.gnused
        ];
        meta = {
          description = "List this flake's checks and build them one at a time.";
          mainProgram = "flake-checks";
        };
        text = builtins.readFile ../scripts/flake-checks.bash;
      };

      plansPkg = inputs.declarative-plans.packages.${system}.plans;
    in
    {
      nixDevModules = {
        analysisShell = {
          enable = true;
          name = "${name}-analysis";
          languages = [
            "rust"
            "python"
          ];
          extraPackages = [
            pkgs.cargo
            pkgs.rustc
          ];
        };

        treefmtPresets = {
          enable = true;
          markdown = false;
          markdownSentencePerLinePkg = inputs.document-skills.packages.${system}.markdown-sentence-per-line;
        };

        plansCheck = {
          enable = true;
          root = ../.;
          preferencesFile = ".agents/skills/software-design-declarative-plan-graph.preferences.md";
          plansPackage = plansPkg;
        };
      };

      checks = import ../tests {
        inherit self system flakeChecks;
        nixpkgs = inputs.nixpkgs;
      };

      treefmt = {
        # lib/bash holds sourced fragments without shebangs and tests/fixtures
        # includes intentional shellcheck failure fixtures.
        programs.shellcheck.enable = false;
        # Test fixtures include intentional CRLF and malformed frontmatter.
        settings.formatter.markdown-sentence-per-line.excludes = [ "tests/**" ];
        settings.global.excludes = [
          ".agents/**" # vendored third-party skills — not ours to reformat
          ".claude/**" # the link to .agents/skills, and other agent config
          "*.bats" # bats `@test` syntax isn't valid sh; shfmt would choke
        ];
      };

      devshells.default = {
        inherit name;
        devshell.startup.skills-hint.text = self.lib.devShellSkillsHint;
        packages = [
          batsWith
          plansPkg
          pkgs.babashka
          pkgs.coreutils
          pkgs.findutils
          pkgs.git
          pkgs.jq
        ];
        commands = [
          {
            category = "ci";
            name = "check";
            help = "Run all flake checks";
            command = "nix flake check";
          }
          {
            category = "ci";
            package = flakeChecks;
            help = "List the flake's checks and build chosen ones (list | run <name>... | all)";
          }
          {
            category = "dev";
            name = "fmt";
            help = "Format repository files with treefmt";
            command = "nix fmt";
          }
          {
            category = "maintenance";
            name = "update-flake";
            help = "Update root flake.lock inputs";
            command = "nix flake update";
          }
        ];
      };
    };
}
