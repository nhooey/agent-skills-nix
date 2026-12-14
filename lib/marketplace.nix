# Marketplace / aggregation helpers — the supported public surface for
# building a flake that pulls several upstream skill flakes, optionally
# prefixes them, and installs an arbitrary skill set, without the
# consumer importing the private `internal.nix` module.
#
# Kept in their own module (rather than inline in lib/default.nix) so both
# the public surface (lib/default.nix) and lib/mk-aggregate-skills-flake.nix
# can use them without importing through default.nix (which would be a
# circular import, since default.nix takes `self`).
#
# Signature convention: every single-system helper here takes
# `{ nixpkgs, system, ... }` and derives `pkgs =
# nixpkgs.legacyPackages.${system}` internally — matching every builder in
# internal.nix / mk-all-skills-flake.nix. `internal.nix` is imported lazily
# with the `nixpkgs` each call is handed, so this module has no top-level
# nixpkgs dependency.
{ }:
let
  withNamePrefix = import ./with-name-prefix.nix { };

  # The plural of `withNamePrefix`: prefix-wrap every skill package a source
  # flake exposes, returning `[ { name; drv; } ]` records keyed by the
  # prefixed skill name. Filtering by `packagePrefix` also drops the
  # source's `default` / `<name>-all` aggregate keys, which downstream
  # helpers (and the aggregate package merge) rely on.
  withNamePrefixSource =
    {
      nixpkgs,
      system,
      namePrefix,
      # An upstream skill flake (has `.packages.<system>`).
      source,
      # Which keys in `source.packages.<system>` count as skills. Defaults
      # to the library's own mkAllSkillsFlake/mkSkillFlake default.
      packagePrefix ? null,
    }:
    let
      internal = import ./internal.nix { inherit nixpkgs; };
      pp = if packagePrefix == null then internal.defaultPackagePrefix else packagePrefix;
      pkgs = nixpkgs.legacyPackages.${system};
      attrs = source.packages.${system};
      keys = internal.skillKeysWithPrefix attrs pp;
    in
    map (
      k:
      let
        wrapped = withNamePrefix {
          inherit pkgs namePrefix;
          skill = attrs.${k};
        };
      in
      {
        name = wrapped.passthru.flakeSkillName;
        drv = wrapped;
      }
    ) keys;

  # Resolve an agent profile by name (public wrapper around the internal
  # resolver) for callers who need the profile directly.
  resolveAgentProfile =
    { nixpkgs, agent }: (import ./internal.nix { inherit nixpkgs; }).resolveAgentProfile agent;

  # Pure-data attrset of supported agent profiles (no nixpkgs needed).
  agentProfiles = import ./agent-profiles.nix;
in
{
  inherit
    withNamePrefixSource
    resolveAgentProfile
    agentProfiles
    ;
}
