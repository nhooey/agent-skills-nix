# home-manager module: reconcile + reap on home-manager activation.
#
# The activation is inherently per-user
# ($HOME/<profile.personalSuffix>, /nix/var/nix/gcroots/per-user/$USER),
# so home-manager's `home.activation` is the natural execution context —
# it works in standalone home-manager, under nix-darwin (via
# home-manager.users.<user>), and under NixOS the same way.
#
# Usage in standalone home-manager:
#
#     imports = [ inputs.agent-skills-nix.homeManagerModules.default ];
#     programs.agent-skills-nix = {
#       enable = true;
#       scope  = "personal";
#       skills = [ inputs.my-skills.packages.${pkgs.system}.skill-foo ];
#     };
#
# nix-darwin / NixOS consumers should import the system-level shim
# (`darwinModules.default` / `nixosModules.default`) instead — it forwards
# `services.agent-skills-nix.*` to this module under `home-manager.users.<user>`.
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
  internal = import ../../lib/internal.nix { inherit nixpkgs; };
  flakeLib = import ../../lib { inherit self; };

  optionDecls = {
    enable = lib.mkEnableOption "${constants.name} home-manager activation hook";
  }
  // import ../../lib/options-agent-skills-nix.nix { inherit lib; };

  cfg = config.programs.${constants.name};
  system = pkgs.stdenv.hostPlatform.system;

  profile = internal.resolveAgentProfile cfg.agent;

  # Accept both single skills (mkSkillFlake — `passthru.isFlakeSkill`)
  # and multi-skill envs (mkSkillsEnv — `passthru.isFlakeSkillsEnv`).
  isFlakeSkillEntry =
    p:
    lib.isDerivation p
    && (
      ((p.passthru or { }) ? isFlakeSkill && p.passthru.isFlakeSkill)
      || ((p.passthru or { }) ? isFlakeSkillsEnv && p.passthru.isFlakeSkillsEnv)
    );

  autoDiscovered = lib.filter isFlakeSkillEntry config.home.packages;

  effectiveSkills = cfg.skills ++ (if cfg.autoDiscover then autoDiscovered else [ ]);

  # Expand each entry into one-or-more `{name; drv}` records. A single
  # skill becomes a 1-element list; a `mkSkillsEnv` becomes its member
  # list as-is (so each member installs to its own
  # `<install-root>/<flakeSkillName>/` directory, not to a nested
  # subtree under the env's name).
  expandSkill =
    drv:
    if drv.passthru.isFlakeSkillsEnv or false then
      drv.passthru.flakeSkillsEnv
    else
      [
        {
          name = drv.passthru.flakeSkillName;
          inherit drv;
        }
      ];

  skillRecords = lib.concatMap expandSkill effectiveSkills;

  reconcile = internal.mkReconcile system {
    appName = "home-manager";
    skills = skillRecords;
    inherit (flakeLib) provenance;
    inherit profile;
  };

  reap = internal.mkReap system {
    appName = "home-manager";
    inherit (flakeLib) provenance;
    inherit profile;
  };

  shouldLinkAntigravity = cfg.linkAntigravityGlobalSkills && cfg.scope != "project";

  globalSkillsTargetPath =
    if cfg.scope == "custom" then
      cfg.root
    else
      "${config.home.homeDirectory}/${profile.personalSuffix}";

  antigravityLinkPaths = lib.filter (
    p: p != profile.personalSuffix && "${config.home.homeDirectory}/${p}" != globalSkillsTargetPath
  ) cfg.antigravityGlobalSkillPaths;

  # The activation forwards the user's scope choice through to the
  # generated bash apps as explicit flags — no env vars, no implicit
  # defaults. Scope=custom requires `root`; the `throwIf` guards below
  # catch the mis-pairing at eval time. Using throwIf rather than the
  # NixOS-style `assertions` list keeps the module portable to evalModules
  # contexts that don't load the assertion-handling module.
  scopeArgs =
    if cfg.scope == "custom" then
      (lib.throwIf (cfg.root == null || cfg.root == "") ''
        programs.${constants.name}.scope = "custom" requires
        programs.${constants.name}.root = "<path>".
      '' "--scope=custom --root=${lib.escapeShellArg (cfg.root or "")}")
    else
      (lib.throwIf (cfg.root != null) ''
        programs.${constants.name}.root is only valid when scope = "custom"
        (got scope = ${builtins.toJSON cfg.scope}).
      '' "--scope=${cfg.scope}");
in
{
  # Legacy option paths; forward to programs.agent-skills-nix.<opt>.
  imports = constants.mkRenamedOptionModules {
    inherit lib;
    fromPrefix = [
      "programs"
      constants.legacyName
    ];
    toPrefix = [
      "programs"
      constants.name
    ];
    optionNames = builtins.attrNames optionDecls;
  };

  options.programs.${constants.name} = optionDecls;

  config = lib.mkIf cfg.enable {
    home.activation.agentSkillsNixReconcile = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      ${reconcile}/bin/reconcile-home-manager ${scopeArgs}
      ${reap}/bin/reap-home-manager ${scopeArgs}
    '';

    home.file = lib.mkIf shouldLinkAntigravity (
      lib.genAttrs antigravityLinkPaths (_: {
        source = config.lib.file.mkOutOfStoreSymlink globalSkillsTargetPath;
      })
    );
  };
}
