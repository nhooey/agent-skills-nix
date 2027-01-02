# Pure IFD-free projections of canonical hook modes, side-effect profiles,
# and per-harness hook capability tables from `agent-harness-specs`
# (`inputs.agent-harness-specs.lib.registry`, loaded via `builtins.fromJSON`).
{
  lib,
  registry,
}:
let
  lifecycle =
    registry.canonical.lifecycle or (throw "harness-specs: registry missing `canonical.lifecycle`");
  projections = registry.projections or (throw "harness-specs: registry missing `projections`");

  hookModes =
    lifecycle.hook_modes or (throw "harness-specs: registry missing `canonical.lifecycle.hook_modes`");
  hookModeAliases =
    lifecycle.hook_mode_aliases
      or (throw "harness-specs: registry missing `canonical.lifecycle.hook_mode_aliases`");
  hookModeCapabilities =
    lifecycle.hook_mode_capabilities
      or (throw "harness-specs: registry missing `canonical.lifecycle.hook_mode_capabilities`");

  sideEffectProfiles =
    projections.side_effect_profiles
      or (throw "harness-specs: registry missing `projections.side_effect_profiles`");
  hookCapabilities =
    projections.hook_capabilities
      or (throw "harness-specs: registry missing `projections.hook_capabilities`");

  normalizeHookMode =
    mode:
    if builtins.elem mode hookModes then
      mode
    else if hookModeAliases ? ${mode} then
      let
        target = hookModeAliases.${mode};
      in
      lib.warn "agent-skills-nix: hook mode '${mode}' is deprecated; use '${target}' instead" target
    else
      throw "agent-skills-nix: unknown hook mode ${builtins.toJSON mode} (expected one of: ${lib.concatStringsSep ", " hookModes})";

  toolsForSideEffectProfile =
    harness: profile:
    if !(sideEffectProfiles ? ${profile}) then
      throw "agent-skills-nix: unknown side-effect profile ${builtins.toJSON profile} (expected one of: ${lib.concatStringsSep ", " (builtins.attrNames sideEffectProfiles)})"
    else if !(sideEffectProfiles.${profile}.by_harness ? ${harness}) then
      throw "agent-skills-nix: unknown harness ${builtins.toJSON harness} for side-effect profile ${builtins.toJSON profile} (expected one of: ${
        lib.concatStringsSep ", " (builtins.attrNames sideEffectProfiles.${profile}.by_harness)
      })"
    else
      sideEffectProfiles.${profile}.by_harness.${harness};

  supportsHookMode =
    harness: event: mode:
    let
      normalized = normalizeHookMode mode;
    in
    if !(hookCapabilities ? ${harness}) then
      throw "agent-skills-nix: unknown harness ${builtins.toJSON harness} in hookCapabilities (expected one of: ${lib.concatStringsSep ", " (builtins.attrNames hookCapabilities)})"
    else if !(hookCapabilities.${harness} ? ${event}) then
      throw "agent-skills-nix: unknown lifecycle event ${builtins.toJSON event} for harness ${builtins.toJSON harness}"
    else if !(hookCapabilities.${harness}.${event}.modes ? ${normalized}) then
      throw "agent-skills-nix: missing mode ${builtins.toJSON normalized} on ${harness}.${event}"
    else
      hookCapabilities.${harness}.${event}.modes.${normalized}.supported;
in
{
  inherit
    hookModes
    hookModeAliases
    hookModeCapabilities
    normalizeHookMode
    sideEffectProfiles
    hookCapabilities
    toolsForSideEffectProfile
    supportsHookMode
    ;
}
