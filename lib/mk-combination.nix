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
  # Optional `check-fragments.yaml` catalog (path, derivation, non-empty
  # string, path-like attrset, or `pkgs -> ...` function) attached to
  # `env.<system>.passthru.checkFragments`. When null, `mkSkillsEnv`
  # propagates a single unique member catalog automatically.
  checkFragments ? null,
  systems ? defaultSystems,
  # Injected by lib/default.nix, as in the other builders.
  provenance,
  defaultSystems,
}:
let
  internal = import ./internal.nix { inherit nixpkgs; };
  mkSkillsEnv = import ./mk-skills-env.nix { };
  checkFragmentsLib = import ./check-fragments.nix { inherit (nixpkgs) lib; };

  pp = if packagePrefix == null then internal.defaultPackagePrefix else packagePrefix;

  forAllSystems = internal.forAllSystems systems;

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
    in
    mkSkillsEnv {
      inherit pkgs;
      name = envName;
      skills = map (k: attrs.${k}) (internal.skillKeysWithPrefix attrs pp);
      checkFragments = checkFragmentsLib.resolveEntry "mkCombination (${envName})" pkgs checkFragments;
    };
in
{
  inherit (agg) packages;
  env = forAllSystems envFor;
}
