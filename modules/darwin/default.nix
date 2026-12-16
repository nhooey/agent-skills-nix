# nix-darwin shim: forwards `services.agent-skills-nix.*` into the home-manager
# module under `home-manager.users.<user>.programs.agent-skills-nix.*`.
#
# The activation itself lives in the home-manager module (see
# `modules/home-manager/default.nix`) — `system.userActivationScripts`, the previous
# integration point, was removed in nix-darwin 25.05, and the activation is
# inherently per-user anyway. This shim exists so darwin configurations can
# wire agent-skills-nix with one import.
#
# Requires home-manager's nix-darwin integration
# (`inputs.home-manager.darwinModules.home-manager`) to be imported by the
# consumer. Without it, `home-manager.users` is undefined and evaluation
# fails with a clear "option not found" error.
#
# Usage:
#
#   modules = [
#     inputs.home-manager.darwinModules.home-manager
#     inputs.agent-skills-nix.darwinModules.default
#     {
#       services.agent-skills-nix = {
#         enable = true;
#         user   = "alice";
#         scope  = "personal";
#         skills = [ inputs.my-skills.packages.aarch64-darwin.skill-foo ];
#       };
#     }
#   ];
{
  self,
  nixpkgs,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  constants = import ../../lib/constants.nix;

  optionDecls = {
    enable = lib.mkEnableOption "${constants.name} user-activation hook (via home-manager)";

    user = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = config.system.primaryUser or null;
      defaultText = lib.literalExpression "config.system.primaryUser";
      example = "alice";
      description = ''
        The home-manager user this module configures. Defaults to
        `system.primaryUser` (the nix-darwin convention for "whoever
        owns this machine"); override to target a different user, or
        set explicitly when `system.primaryUser` isn't configured.
        Must resolve to a non-null, non-empty string when
        `services.${constants.name}.enable = true`.
      '';
    };
  }
  # The data options forwarded verbatim into the home-manager module
  # (`skills`, `autoDiscover`, `agent`, `scope`, `root`,
  # `linkAntigravityGlobalSkills`, `antigravityGlobalSkillPaths`) — shared so
  # the shim's option types stay in lockstep with what it forwards into.
  // import ../../lib/options-agent-skills-nix.nix { inherit lib; };

  cfg = config.services.${constants.name};
in
{
  # Legacy option paths; forward to services.agent-skills-nix.<opt>.
  imports = constants.mkRenamedOptionModules {
    inherit lib;
    fromPrefix = [
      "services"
      constants.legacyName
    ];
    toPrefix = [
      "services"
      constants.name
    ];
    optionNames = builtins.attrNames optionDecls;
  };

  options.services.${constants.name} = optionDecls;

  config = lib.mkIf cfg.enable (
    let
      resolvedUser = lib.throwIf (cfg.user == null || cfg.user == "") ''
        services.${constants.name}.user resolved to null/empty. Either
        set `system.primaryUser` in your nix-darwin configuration,
        or pass `services.${constants.name}.user = "<username>";`
        explicitly. The activation is per-user, so the module needs
        to know which user's home-manager session to attach to.
      '' cfg.user;
    in
    {
      home-manager.users.${resolvedUser} = {
        imports = [ (import ../home-manager { inherit self nixpkgs; }) ];
        programs.${constants.name} = {
          enable = true;
          inherit (cfg)
            skills
            autoDiscover
            agent
            scope
            root
            linkAntigravityGlobalSkills
            antigravityGlobalSkillPaths
            ;
        };
      };
    }
  );
}
