# A "combination": a curated cross-cutting union of skills, returned in
# the canonical source-able shape. A thin wrapper over
# mkAggregateSkillsFlake — the aggregate is already source-able (it returns
# `packages`), so the only thing a combination adds is one home-manager
# `env` per system. So a combination is, by construction, both directly
# consumable (packages/apps/reconcile) and re-composable as a source
# (`{ source = it; }`), with no hand-wrapper to drop `packages` on the floor.
#
# A dedicated helper rather than enriching mkAggregateSkillsFlake: not every
# aggregate wants an env (it's a home-manager activation carrier, a separate
# consumption path), and folding it in would force an `envName` the aggregate
# has no natural value for.
{
  nixpkgs,
  # Identical to mkAggregateSkillsFlake.sources.
  sources,
  # Identical to mkAggregateSkillsFlake.exclude.
  exclude ? [ ],
  # Reconcile-ownership appName, e.g. "agent-skills-nixpkgs-authoring".
  name,
  # Home-manager env package name. Defaults to `name`.
  envName ? name,
  # null uses the library default (`agent-skill-`), matching the aggregate.
  packagePrefix ? null,
  agent ? "claude-code",
  # Identical to mkAggregateSkillsFlake.preferences.
  preferences ? { },
  # Identical to mkAggregateSkillsFlake.projectUpdateCommand.
  projectUpdateCommand ? null,
  # Optional per-skill `{ <skill-name> = <source | pkgs -> source | null>; }`
  # map merged losslessly with member `passthru.checkFragments` /
  # `passthru.checkFragmentsBySkill` onto
  # `env.<system>.passthru.checkFragmentsBySkill` (omitted when empty).
  # Every key must match a member skill name; single-catalog values and legacy
  # `default` keys fail evaluation.
  checkFragmentsBySkill ? { },
  systems ? defaultSystems,
  # Injected by lib/default.nix, as in the other builders.
  provenance,
  defaultSystems,
  agentProfiles,
}:
let
  inherit (nixpkgs) lib;
  internal = import ./internal.nix { inherit nixpkgs agentProfiles; };
  mkSkillsEnv = import ./mk-skills-env.nix { };
  checkFragmentsLib = import ./check-fragments.nix { inherit lib; };

  pp = if packagePrefix == null then internal.defaultPackagePrefix else packagePrefix;

  forAllSystems = internal.forAllSystems systems;

  normalizedCheckFragmentsBySkill = checkFragmentsLib.normalizeMap "mkCombination (${envName})" checkFragmentsBySkill;

  # The whole install/reconcile surface AND the source-able package set;
  # a combination *is* this plus an env, so reuse it verbatim.
  agg = import ./mk-aggregate-skills-flake.nix {
    inherit
      nixpkgs
      sources
      exclude
      name
      agent
      systems
      provenance
      defaultSystems
      agentProfiles
      preferences
      projectUpdateCommand
      ;
    packagePrefix = pp;
  };

  # One env per system over the aggregate's prefixed skill drvs. Same
  # `skillKeysWithPrefix` sift the aggregate uses internally — lifted here
  # so callers stop hand-rolling it (and stop dropping `packages`). Drvs are
  # reused, not rebuilt; each already carries the `flakeSkillName` mkSkillsEnv
  # needs.
  envFor =
    system:
    let
      pkgs = nixpkgs.legacyPackages.${system};
      attrs = agg.packages.${system};
      resolvedBySkill = lib.filterAttrs (_: v: v != null) (
        lib.mapAttrs (
          skillName: raw: checkFragmentsLib.resolveEntry "mkCombination (${envName}, ${skillName})" pkgs raw
        ) normalizedCheckFragmentsBySkill
      );
    in
    mkSkillsEnv {
      inherit pkgs;
      name = envName;
      skills = map (k: attrs.${k}) (internal.skillKeysWithPrefix attrs pp);
      checkFragmentsBySkill = resolvedBySkill;
    };
in
{
  inherit (agg) packages;
  env = forAllSystems envFor;
}
