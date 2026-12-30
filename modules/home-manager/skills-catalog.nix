# Home Manager module: pre-built skill catalog + zero-Nix-eval direnv stdlib hook.
#
# Installs the pre-built skill catalog derivation (from `agent-skills-nixpkgs`'s
# `packages.<system>.catalog`) into `${XDG_DATA_HOME:-$HOME/.local/share}/agent-skills-catalog`
# via `xdg.dataFile`, puts `agent-skills-catalog-reconcile` on PATH via `home.packages`,
# and wires `use_skills` plus a `use_flake` wrapper into `programs.direnv.stdlib`.
#
# Usage in Home Manager:
#
#     imports = [ inputs.agent-skills-nix.homeManagerModules.skills-catalog ];
#     programs.agent-skills-nix.catalog = {
#       enable = true;
#       catalog = inputs.agent-skills-nixpkgs.packages.${pkgs.stdenv.hostPlatform.system}.catalog;
#     };
{
  config,
  lib,
  pkgs,
  ...
}:
let
  constants = import ../../lib/constants.nix;
  cfg = config.programs.${constants.name}.catalog;
  reconciler = pkgs.callPackage ../../pkgs/skills-catalog-reconcile { };
in
{
  options.programs.${constants.name}.catalog = {
    enable = lib.mkEnableOption "pre-built agent skills catalog and zero-eval direnv hook";

    catalog = lib.mkOption {
      type = lib.types.package;
      description = ''
        Pre-built skill catalog derivation (such as `agent-skills-nixpkgs`'s
        `packages.<system>.catalog`) containing `catalog.json` and `skills/<name>/`.
      '';
    };

    installMode = lib.mkOption {
      type = lib.types.enum [
        "symlink"
        "copy"
      ];
      default = "symlink";
      description = ''
        How `agent-skills-catalog-reconcile` installs repo-local skills under
        `.agents/skills/`:

          • `"symlink"` (default) — creates symlinks pointing into the Nix store.
          • `"copy"` — materializes managed workspace-confined directory copies
            carrying `.agent-skills-catalog-managed.json` so harnesses that
            confine project skill discovery to active workspace roots (such as
            Antigravity CLI subagents and long-lived sessions across catalog
            rebuilds) load project skills without `--add-dir` overrides.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    xdg.dataFile."agent-skills-catalog".source = cfg.catalog;

    home.packages = [ reconciler ];

    programs.direnv.stdlib =
      builtins.replaceStrings
        [
          "@reconciler@"
          "@installMode@"
        ]
        [
          "${reconciler}"
          cfg.installMode
        ]
        (builtins.readFile ../../lib/bash/direnv-skills-catalog.sh);
  };
}
