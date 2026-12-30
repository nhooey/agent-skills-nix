# Consumer-side wrapper that re-prefixes a pre-built skill (or skills
# env) without requiring access to the upstream source tree. Two
# scenarios it covers:
#
#   • Skill-pack author shipping multiple namespaced variants of the
#     same pack from a single flake.
#   • Downstream consumer pulling a pack from an upstream flake and
#     namespacing it under their own prefix to avoid collisions with
#     other vendored packs in `~/.claude/skills/`.
#
# Behavior: produces a new derivation with the same on-disk contents as
# the input but moved to `share/agent-skills/<prefix>-<oldName>/`. The
# `SKILL.md` frontmatter `name:` and the `.agent-skills-nix-managed.json`
# sentinel `skillName` are rewritten to the prefixed name, and its
# `contentHash` becomes a hash of the original's and the new name, so it
# stays independent of the nixpkgs the original was built against;
# everything else in the sentinel (managedBy*, originalSkillName,
# version, ...) is preserved verbatim so traceability back to the
# upstream lineage survives. Passthru is refreshed so the wrapped drv behaves like a
# first-class `mkSkill` output to the rest of the library (home-manager
# activation, installer, reconcile, mkSkillsEnv).
#
# A `-` separator is auto-inserted between prefix and old name, matching
# the rest of the library's `packagePrefix` defaults. Chaining wrappers
# is fine: `withNamePrefix "a" (withNamePrefix "b" s)` ⇒ `a-b-<orig>`.
#
# Usage (single skill):
#
#   agent-skills-nix.lib.withNamePrefix {
#     pkgs       = nixpkgs.legacyPackages.${system};
#     namePrefix = "gstack";
#     skill      = agent-skills-nixpkgs.packages.${system}.skill-foo;
#   }
#   # → drv with passthru.flakeSkillName = "gstack-foo"
#
# Usage (skills env from mkAllSkillsFlake / mkSkillsEnv):
#
#   agent-skills-nix.lib.withNamePrefix {
#     pkgs       = nixpkgs.legacyPackages.${system};
#     namePrefix = "superpowers";
#     skill      = agent-skills-nixpkgs.packages.${system}.default;
#   }
#   # → env whose flakeSkillsEnv members are individually prefix-wrapped
{ }:
{
  # Nixpkgs instance for the target system. Used for stdenvNoCC + jq +
  # replaceVars + symlinkJoin. Same shape as mkSkillsEnv's `pkgs`.
  pkgs,
  # Prefix string. Required; non-empty. Validated against
  # `^[a-z0-9][a-z0-9-]*$` so the combined `<prefix>-<oldName>` can
  # still satisfy Claude Code's `^[a-z0-9-]{1,64}$` name constraint
  # (the combined length is asserted per-skill in `wrapOne`). An
  # auto-inserted `-` separator joins prefix and old name.
  namePrefix,
  # Either a single skill drv (carrying `passthru.isFlakeSkill`) or a
  # skills env drv (carrying `passthru.isFlakeSkillsEnv`). Anything
  # else throws — keeps the helper honest about what it can re-wrap.
  skill,
}:
let
  inherit (pkgs) lib;
  constants = import ./constants.nix;

  # Name rules shared with the build-side `mkSkill` (lib/skill-name.nix).
  validators = import ./skill-name.nix { inherit (pkgs) lib; };
  checkFragmentsLib = import ./check-fragments.nix { inherit (pkgs) lib; };
  mkSkillsEnv = import ./mk-skills-env.nix { };

  # The same frontmatter-normalizing awk `mkSkill` uses, written to a file
  # so we run it with `awk -f` instead of inlining a second copy. See
  # lib/normalize-frontmatter.nix for the rename contract.
  normalizeFrontmatterAwk = pkgs.writeText "normalize-skill-frontmatter.awk" (
    import ./normalize-frontmatter.nix
  );

  validPrefix = validators.validateNamePrefix namePrefix;

  # Wrap a single skill: copy contents under the new directory name,
  # rewrite frontmatter + sentinel, refresh passthru.
  wrapOne =
    drv:
    let
      oldName =
        drv.passthru.flakeSkillName or (throw ''
          ${constants.name}.lib.withNamePrefix: input drv must be an ${constants.name}
          skill (carrying `passthru.flakeSkillName`). Got a derivation
          without that attribute.
        '');
      newName = "${validPrefix}-${oldName}";
    in
    assert lib.assertMsg (validators.isValidSkillName newName) (
      "${constants.name}.lib.withNamePrefix: combined name "
      + builtins.toJSON newName
      + " violates Claude Code's name rule ^[a-z0-9-]{1,64}$ "
      + "(lowercase letters, digits, hyphens; ≤64 chars). "
      + "Use a shorter `namePrefix`."
    );
    pkgs.stdenvNoCC.mkDerivation {
      pname = "agent-skill-${newName}";
      version = drv.version or "0.1.0";
      dontUnpack = true;
      nativeBuildInputs = [ pkgs.jq ];
      passthru = {
        isFlakeSkill = true;
        flakeSkillName = newName;
      }
      // checkFragmentsLib.passthroughAttrs (drv.passthru.checkFragments or null);
      # The install script lives in its own file; see it for each value.
      installPhase = "source ${
        pkgs.replaceVars ./bash/with-name-prefix-install-phase.bash {
          srcRoot = lib.escapeShellArg "${drv}";
          oldName = lib.escapeShellArg oldName;
          newName = lib.escapeShellArg newName;
          normalizeFrontmatterAwk = lib.escapeShellArg normalizeFrontmatterAwk;
          contentHashBash = lib.escapeShellArg "${./bash/content-hash.bash}";
          sentinelFile = lib.escapeShellArg constants.sentinelFile;
          legacySentinelFile = lib.escapeShellArg constants.legacySentinelFile;
        }
      }\n";
      meta = drv.meta or { };
    };

  isEnv = (skill.passthru.isFlakeSkillsEnv or false);
  isSkill = (skill.passthru.isFlakeSkill or false);
in
if isEnv then
  mkSkillsEnv {
    inherit pkgs;
    name = "${validPrefix}-${skill.name or "agent-skills-env"}";
    skills = map (m: wrapOne m.drv) skill.passthru.flakeSkillsEnv;
    checkFragmentsBySkill = checkFragmentsLib.prefixBySkillMap validPrefix (
      skill.passthru.checkFragmentsBySkill or { }
    );
  }
else if isSkill then
  wrapOne skill
else
  throw ''
    ${constants.name}.lib.withNamePrefix: `skill` must be a derivation
    produced by ${constants.name}'s `mkSkillFlake` / `mkAllSkillsFlake` /
    `mkSkillsEnv` (carrying `passthru.isFlakeSkill` or
    `passthru.isFlakeSkillsEnv`). Got a derivation with neither.
  ''
