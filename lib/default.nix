# `self` is this flake's own source — needed so callers don't have to
# pass through provenance (rev, dirty flag) to mkSkill manually.
let
  constants = import ./constants.nix;

  # Hardcoded canonical URL for this lineage, baked into every skill's
  # provenance sentinel. A fork that wants its own lineage passes its own
  # `upstreamUrl` (or edits this string).
  defaultUpstreamUrl = "github:nhooey/${constants.name}";
in
{
  self,
  upstreamUrl ? defaultUpstreamUrl,
}:
let
  # `lib` via this flake's own nixpkgs input, so default.nix keeps its
  # `{ self }` call shape (no nixpkgs threaded from callers) yet can use
  # pure helpers like `lib.removeSuffix`.
  inherit (self.inputs.nixpkgs) lib;

  # Per-build provenance baked into every skill derivation's sentinel.
  # - `rev`: parent commit, clean SHA whether the build was clean or dirty.
  #   `self.dirtyRev` looks like "<sha>-dirty"; `removeSuffix` strips it so
  #   `rev` is always a clean SHA (the dirty flag lives in its own field).
  # - `dirty`: quick boolean check; consumers can short-circuit on `false`.
  # - `narHash`: content hash of the source as Nix sees it. Differentiates
  #   two dirty builds on the same parent commit (different uncommitted
  #   changes → different narHash). Always present, clean or dirty.
  provenance = {
    inherit upstreamUrl;
    rev = lib.removeSuffix "-dirty" (self.rev or self.dirtyRev or "unknown");
    dirty = !(self ? rev);
    narHash = self.narHash or "unknown";
  };

  # Default system set, sourced from the `nix-systems/default` flake input
  # rather than a hardcoded list, excluding `x86_64-darwin` (dropped by
  # Nixpkgs 26.11). Threaded into every builder as the default for `systems`,
  # so downstream consumers can retarget it by overriding the `systems` input
  # (`agent-skills-nix.inputs.systems.follows = "systems"`) without forking.
  defaultSystems = builtins.filter (system: system != "x86_64-darwin") (import self.inputs.systems);

  # Agent profiles projected from `agent-harness-specs` (IFD-free JSON) plus
  # external overlays.
  inherit
    (import ./agent-profiles.nix {
      inherit lib;
      registry = self.inputs.agent-harness-specs.lib.registry;
    })
    agentProfiles
    ;

  # Canonical hook modes, side-effect profiles, and per-harness hook capability
  # tables projected from `agent-harness-specs` (IFD-free JSON).
  harnessSpecs = import ./harness-specs.nix {
    inherit lib;
    registry = self.inputs.agent-harness-specs.lib.registry;
  };

  # Marketplace / aggregation helpers. Defined in their own module so
  # mk-aggregate-skills-flake.nix can reuse them without importing through
  # this file (which takes `self`, so re-entering it would be circular).
  marketplace = import ./marketplace.nix { inherit agentProfiles; };
in
{
  inherit
    upstreamUrl
    provenance
    defaultSystems
    harnessSpecs
    ;

  mkSkillFlake =
    args:
    import ./mk-skill-flake.nix (
      args
      // {
        inherit provenance defaultSystems agentProfiles;
      }
    );

  mkAllSkillsFlake =
    args:
    import ./mk-all-skills-flake.nix (
      args
      // {
        inherit provenance defaultSystems agentProfiles;
      }
    );

  # Pure-nixpkgs skill repository flake builder (no flake-parts, systems,
  # devshell, or treefmt-nix required in consumers).
  mkSkillRepoFlake =
    args:
    import ./mk-skill-repo-flake.nix (
      args
      // {
        inherit provenance defaultSystems agentProfiles;
      }
    );

  # Discover canonical per-skill `<dir>/<skill>/check-fragments.yaml` catalogs
  # for passing to `mkAllSkillsFlake` / `mkSkillRepoFlake`. Rejects legacy root
  # `<dir>/check-fragments.yaml` and `default/check-fragments.yaml`.
  inherit (import ./check-fragments.nix { inherit lib; }) discoverCheckFragments;

  # Multi-skill env (the `pkgs.buildEnv` analogue for skills). Takes
  # already-built skill drvs — no provenance threading needed because
  # each member carries its own.
  mkSkillsEnv = import ./mk-skills-env.nix { };

  # Consumer-side prefix wrapper. Takes a pre-built skill or skills env
  # and emits a renamed copy under `<namePrefix>-<oldName>/`, refreshing
  # frontmatter, sentinel, and passthru. No provenance threading — the
  # input already carries its lineage in the sentinel, and the wrapper
  # leaves those fields alone.
  withNamePrefix = import ./with-name-prefix.nix { };

  # ── Marketplace / aggregation surface ────────────────────────────────
  # Convenience functions for flakes that aggregate several upstream skill
  # flakes (the "marketplace" consumer), so they never need to import the
  # private `internal.nix` module.
  inherit (marketplace)
    # The plural of withNamePrefix: prefix-wrap every skill in a source.
    withNamePrefixSource
    # Profile resolver + raw profile data, for callers that need them.
    resolveAgentProfile
    agentProfiles
    ;

  # The whole marketplace in one call: merge an optional local skillsDir
  # with a list of (optionally prefixed) upstream source flakes into one
  # package set.
  mkAggregateSkillsFlake =
    args:
    import ./mk-aggregate-skills-flake.nix (
      args
      // {
        inherit provenance defaultSystems agentProfiles;
      }
    );

  # A curated combination: an aggregate that is also a valid source, bundled
  # with one home-manager `env` per system.
  mkCombination =
    args:
    import ./mk-combination.nix (
      args
      // {
        inherit provenance defaultSystems agentProfiles;
      }
    );

  # Startup customization token budget check helper for any skill set, skills
  # env, or skill directory, with optional workspace rules and MCP reserve.
  inherit (import ./skill-budget.nix) mkBudgetCheck;

  # Flake lock deduplication check helper: fails if a flake.lock contains
  # duplicate skill repository nodes (numeric-suffix names or duplicate
  # owner/repo locators).
  inherit (import ./skill-lock.nix) mkSkillLockCheck;

  # Schema-based preference validator check helper: validates user and project
  # `.agents/skills/<skill>.preferences.md` files against active reconciled
  # skills' `preferences.defaults.md` schemas.
  inherit (import ./skill-preferences.nix) mkPreferencesCheck;

  # Non-fatal devShell onboarding hint snippet and wrapper for contributors
  # without the Home Manager skills catalog.
  devShellSkillsHint = builtins.readFile ./bash/devshell-skills-hint.sh;
  mkDevShellSkillsHint =
    { pkgs }:
    pkgs.writeShellApplication {
      name = "agent-skills-devshell-hint";
      runtimeInputs = [ ];
      meta = {
        description = "Emit a non-fatal onboarding hint when .agents/skills.yaml is unreconciled without Home Manager.";
        mainProgram = "agent-skills-devshell-hint";
      };
      text = builtins.readFile ./bash/devshell-skills-hint.sh;
    };

  # Pure-nixpkgs mechanical skill check builders (shipped-file link integrity,
  # shipped-script linting, and public-leak guard).
  mkShippedLinksCheck =
    args@{ pkgs, ... }:
    (import ./skill-checks.nix { inherit pkgs; }).mkShippedLinksCheck (
      builtins.removeAttrs args [ "pkgs" ]
    );
  mkShippedScriptsCheck =
    args@{ pkgs, ... }:
    (import ./skill-checks.nix { inherit pkgs; }).mkShippedScriptsCheck (
      builtins.removeAttrs args [ "pkgs" ]
    );
  mkPublicLeakCheck =
    args@{ pkgs, ... }:
    (import ./skill-checks.nix { inherit pkgs; }).mkPublicLeakCheck (
      builtins.removeAttrs args [ "pkgs" ]
    );

  # Versioned JSON Schema 2020-12 for `.agents/skills.yaml` and offline
  # `check-jsonschema` flake check builder.
  schemas = {
    skillsManifest = (import ./skills-manifest-schema.nix).schemaFile;
  };
  inherit (import ./skills-manifest-schema.nix) mkSkillsManifestCheck;
}
