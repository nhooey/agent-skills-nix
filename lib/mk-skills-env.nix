# Bundle several already-built skill derivations into a single
# environment-style derivation, the same way `pkgs.buildEnv` /
# `pkgs.symlinkJoin` combine packages into one filesystem tree.
#
# Why this exists: `programs.agent-skills-nix.skills` is a flat list of
# packages. Without a multi-skill carrier, consumers either list 11
# skills inline at every call site or hand-roll a `symlinkJoin` whose
# `passthru` is empty and breaks the reconcile loop ("attribute
# 'flakeSkillName' missing"). This helper produces a drv that:
#
#   • is `nix run`/`nix build`-runnable like any other package, so
#     `nix run github:owner/repo#agent-skills-foo-all` still yields an
#     on-disk tree under `share/agent-skills/<each-skill>/`, and
#
#   • carries `passthru.isFlakeSkillsEnv = true` and
#     `passthru.flakeSkillsEnv = [{ name; drv; }]` so the
#     home-manager-module expands the env back into per-skill
#     records on activation, with each member installed under its
#     own `~/.claude/skills/<flakeSkillName>/` directory.
#
# Members are real `mkSkill` outputs (carrying their own
# `passthru.flakeSkillName`); the env is just a wrapper that lets a
# pre-curated list of them travel as a single package attribute.
#
# Usage:
#
#   agent-skills-nix.lib.mkSkillsEnv {
#     pkgs = nixpkgs.legacyPackages.${system};
#     name = "agent-skills-git-all";
#     skills = map (n: base.packages.${system}."agent-skill-${n}") [
#       "git-branch-naming"
#       "git-commit-message-format"
#       # ...
#     ];
#   }
{ }:
{
  # Nixpkgs instance for the target system. Used for `symlinkJoin`.
  pkgs,
  # Derivation name (also the package attribute key consumers expose).
  name,
  # List of skill derivations produced by `mkSkillFlake` /
  # `mkAllSkillsFlake`. Each must carry `passthru.flakeSkillName`.
  skills,
  # Optional `{ <skill-name> = <source>; }` map merged losslessly with
  # member `passthru.checkFragments` / `passthru.checkFragmentsBySkill` onto
  # `passthru.checkFragmentsBySkill` (omitted when empty). Every key must
  # match a member's `flakeSkillName`.
  checkFragmentsBySkill ? { },
}:
let
  inherit (pkgs) lib;
  constants = import ./constants.nix;
  inherit (import ./skill-name.nix { inherit lib; }) assertUniqueSkillNames;
  checkFragmentsLib = import ./check-fragments.nix { inherit lib; };

  members = map (drv: {
    name =
      drv.passthru.flakeSkillName or (throw ''
        mkSkillsEnv '${name}': every member of `skills` must be a
        derivation produced by ${constants.name}'s `mkSkillFlake` /
        `mkAllSkillsFlake` (carrying `passthru.flakeSkillName`). Got
        a derivation without that attribute; if you're trying to nest
        a `mkSkillsEnv` inside another, inline the member skills
        instead — nested envs aren't supported.
      '');
    inherit drv;
  }) skills;

  # Two members installing under the same name would clobber each other at
  # ~/.claude/skills/<name> (and silently collide in this symlinkJoin); fail
  # loud at eval with a fix suggestion.
  checkedMembers = assertUniqueSkillNames {
    label = "mkSkillsEnv '${name}'";
    skills = members;
  };

  extraBySkill =
    if checkFragmentsBySkill == null then
      { }
    else
      checkFragmentsLib.validateBySkillMap "mkSkillsEnv '${name}'" checkFragmentsBySkill;
  memberNames = map (m: m.name) checkedMembers;
  unknownExtraKeys = lib.subtractLists memberNames (builtins.attrNames extraBySkill);

  memberBySkill = checkFragmentsLib.collectFromMembers "mkSkillsEnv '${name}'" checkedMembers;
  effectiveBySkill = checkFragmentsLib.mergeBySkillMaps "mkSkillsEnv '${name}'" [
    memberBySkill
    extraBySkill
  ];
in
assert lib.assertMsg (unknownExtraKeys == [ ]) (
  "mkSkillsEnv '${name}': checkFragmentsBySkill names no member skill: "
  + lib.concatStringsSep ", " unknownExtraKeys
);
pkgs.symlinkJoin {
  inherit name;
  paths = map (m: m.drv) checkedMembers;
  passthru = {
    isFlakeSkillsEnv = true;
    flakeSkillsEnv = checkedMembers;
  }
  // checkFragmentsLib.passthroughBySkillAttrs effectiveBySkill;
}
