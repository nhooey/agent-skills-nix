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
    inputs.treefmt-nix.flakeModule
  ];

  # Dev-shell options consumed by `devshellSkillsModule` (imported alongside
  # this module in the `dev` partition). Defaults already target
  # `skills-devshell/` at project scope with reconcile/purge, so only `name`
  # differs from the stock defaults.
  ${name}.devshellSkills.name = name;

  perSystem =
    { pkgs, system, ... }:
    let
      # bats + the assertion/file/support helper libraries — the same set
      # checks.nix builds, so contributors can run the suite by hand.
      batsWith = pkgs.bats.withLibraries (p: [
        p.bats-support
        p.bats-assert
        p.bats-file
      ]);

      # The repository's own tools (scripts/), on the dev shell's PATH.
      tools = import ../scripts { inherit pkgs; };

      plansPkg = inputs.declarative-plans.packages.${system}.plans;
    in
    {
      checks =
        (import ../checks.nix {
          inherit self system;
          nixpkgs = inputs.nixpkgs;
        })
        // {
          plans =
            pkgs.runCommand "plans-check"
              {
                nativeBuildInputs = [
                  plansPkg
                  pkgs.jq
                ];
              }
              ''
                set -euo pipefail
                out_json=$(plans -C ${self} check --json)
                echo "$out_json"
                jq -e '.ok == true and (.errors | length == 0) and (.warnings | length == 0)' <<<"$out_json" >/dev/null
                touch "$out"
              '';
        };

      treefmt = {
        projectRootFile = "flake.nix";
        programs.nixfmt.enable = true;
        programs.shfmt = {
          enable = true;
          indent_size = 2;
        };
        settings.formatter.markdown-sentence-per-line = {
          command = pkgs.lib.getExe inputs.document-skills.packages.${system}.markdown-sentence-per-line;
          includes = [ "*.md" ];
          # Test fixtures include intentional CRLF and malformed frontmatter.
          excludes = [ "tests/**" ];
        };
        settings.global.excludes = [
          ".agents/**" # vendored third-party skills — not ours to reformat
          ".claude/**" # the link to .agents/skills, and other agent config
          "*.bats" # bats `@test` syntax isn't valid sh; shfmt would choke
        ];
      };

      # The motd, install-skills startup, and standard + skills command
      # lists come from the dev-shell module (imported in the `dev` partition);
      # this repo adds only its own tool `packages`. devshell `packages` is a
      # list option, so these concatenate onto whatever the module contributes.
      devshells.default.packages = [
        batsWith
        plansPkg
        pkgs.babashka
        pkgs.coreutils
        pkgs.findutils
        pkgs.git
        pkgs.jq
      ];
      devshells.default.commands = [
        {
          category = "ci";
          package = tools.flake-checks;
          help = "List the flake's checks and build chosen ones (list | run <name>... | all)";
        }
      ];
    };
}
