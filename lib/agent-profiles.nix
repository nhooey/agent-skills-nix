# Pure projection of supported agent profiles from `agent-harness-specs`
# (`inputs.agent-harness-specs.lib.registry`, loaded via `builtins.fromJSON`
# with zero IFD), layered with external harnesses absent from the registry.
#
# Each profile picks where a skill lands under personal scope
# (`$HOME/<personalSuffix>`) and under project scope
# (`<project-root>/<projectSuffix>`).
#
# `projectLink` (optional) is a project-root-relative path that install and
# reconcile point at `projectSuffix` with a relative symlink at project
# scope. Claude Code reads project skills from `.claude/skills/`, so its
# profile installs into the shared `.agents/skills/` and links
# `.claude/skills -> ../.agents/skills`.
#
# `displayName` names the agent in reconcile's reports.
# `personalTakesPrecedence` (optional, default false) is derived from
# `artifact.skills.precedence_order` and says the agent uses the personal
# scope's skill when the project holds one of the same name.
{
  lib,
  registry,
}:
let
  rootEnvOverrides = registry.canonical.discovery.root_env_overrides;

  # Build `$ENV_VAR/` -> `<replaces>/` rewrite pairs from the canonical
  # `root_env_overrides` table, plus `$XDG_CONFIG_HOME/` -> `$HOME/.config/`.
  envVarPrefixes =
    lib.mapAttrsToList (varName: spec: {
      from = "\$${varName}/";
      to = "${spec.replaces}/";
    }) rootEnvOverrides
    ++ [
      {
        from = "$XDG_CONFIG_HOME/";
        to = "$HOME/.config/";
      }
    ];

  # Two expansion passes normalize chained replacements such as
  # `$OPENCODE_CONFIG_DIR/` -> `$XDG_CONFIG_HOME/opencode/` -> `$HOME/.config/opencode/`.
  expandOnce =
    path:
    lib.foldl' (
      acc: pair: if lib.hasPrefix pair.from acc then pair.to + lib.removePrefix pair.from acc else acc
    ) path envVarPrefixes;

  expandPlaceholders = path: expandOnce (expandOnce path);

  # Strip trailing `/<placeholder>/SKILL.md` segments to get the containing skills dir.
  stripSkillLeaf =
    rawPath:
    let
      segments = lib.splitString "/" rawPath;
      n = builtins.length segments;
    in
    if n >= 3 && builtins.elemAt segments (n - 1) == "SKILL.md" then
      lib.concatStringsSep "/" (lib.take (n - 2) segments)
    else
      throw "agent-profiles: expected skills path ending in `/<name>/SKILL.md`, got ${builtins.toJSON rawPath}";

  # Convert a registry skills location path into a scope-root-relative suffix
  # (`$HOME/<suffix>` for personal scope, `<project-root>/<suffix>` for project scope).
  scopeRelativeSuffix =
    scope: rawPath:
    let
      dirPath = expandPlaceholders (stripSkillLeaf rawPath);
    in
    if scope == "scope.personal" then
      if lib.hasPrefix "$HOME/" dirPath then
        lib.removePrefix "$HOME/" dirPath
      else
        throw "agent-profiles: expected personal skills path under `$HOME/`, got ${builtins.toJSON rawPath} (expanded: ${builtins.toJSON dirPath})"
    else if scope == "scope.project" then
      if lib.hasPrefix "$CWD/" dirPath then
        lib.removePrefix "$CWD/" dirPath
      else if lib.hasPrefix "$PROJECT_ROOT/" dirPath then
        lib.removePrefix "$PROJECT_ROOT/" dirPath
      else
        throw "agent-profiles: expected project skills path under `$CWD/` or `$PROJECT_ROOT/`, got ${builtins.toJSON rawPath}"
    else
      throw "agent-profiles: unsupported scope ${builtins.toJSON scope}";

  # Look up the unique primary `skills_dir` location for a harness and scope.
  primarySkillsSuffix =
    harness: scope:
    let
      locations = registry.harnesses.${harness}.discovery.artifacts."artifact.skills".locations;
      matches = builtins.filter (
        loc: loc.scope == scope && (loc.role or null) == "skills_dir" && (loc.primary or false)
      ) locations;
    in
    if builtins.length matches == 1 then
      scopeRelativeSuffix scope (builtins.head matches).path
    else
      throw "agent-profiles: expected exactly one primary skills_dir for ${harness} (${scope}), found ${toString (builtins.length matches)}";

  indexOf =
    needle: list:
    let
      go =
        i:
        if i >= builtins.length list then
          null
        else if builtins.elemAt list i == needle then
          i
        else
          go (i + 1);
    in
    go 0;

  personalTakesPrecedence =
    harness:
    let
      order = registry.harnesses.${harness}.discovery.artifacts."artifact.skills".precedence_order;
      personalIdx = indexOf "scope.personal" order;
      projectIdx = indexOf "scope.project" order;
    in
    personalIdx != null && projectIdx != null && personalIdx < projectIdx;

  # Shared cross-harness project skills directory (`.agents/skills`), derived
  # from the registry's shared project skills convention.
  sharedProjectSuffix = primarySkillsSuffix "antigravity-cli" "scope.project";

  # Mapping from `agent-skills-nix` profile names onto `agent-harness-specs`
  # harness IDs. Harnesses with `useSharedProjectDir` install project skills
  # into `sharedProjectSuffix` and symlink their native project directory to it
  # via `projectLink`.
  registryBindings = {
    claude-code = {
      harness = "claude-code";
      useSharedProjectDir = true;
    };
    codex = {
      harness = "codex";
    };
    antigravity = {
      harness = "antigravity-cli";
    };
    opencode = {
      harness = "opencode";
    };
  };

  projectHarnessProfile =
    {
      harness,
      useSharedProjectDir ? false,
    }:
    let
      spec = registry.harnesses.${harness};
      personalSuffix = primarySkillsSuffix harness "scope.personal";
      nativeProjectSuffix = primarySkillsSuffix harness "scope.project";
      projectSuffix = if useSharedProjectDir then sharedProjectSuffix else nativeProjectSuffix;
      takesPrecedence = personalTakesPrecedence harness;
    in
    {
      displayName = spec.meta.display_name;
      inherit personalSuffix projectSuffix;
    }
    // lib.optionalAttrs (projectSuffix != nativeProjectSuffix) {
      projectLink = nativeProjectSuffix;
    }
    // lib.optionalAttrs takesPrecedence {
      personalTakesPrecedence = true;
    };

  # External harnesses supported by `agent-skills-nix` that are absent from
  # `agent-harness-specs`. Keep registry-backed harnesses in `registryBindings`.
  externalProfiles = {
    cursor = {
      displayName = "Cursor";
      personalSuffix = ".cursor/skills";
      projectSuffix = ".cursor/skills";
    };
  };

  projectedProfiles = lib.mapAttrs (_: projectHarnessProfile) registryBindings;

  # Antigravity CLI personal skills directories under its data and config
  # roots (`.gemini/antigravity-cli/skills` and `.gemini/config/skills`),
  # projected from `antigravity-cli`'s direct-scan personal skills locations.
  antigravitySpec = registry.harnesses."antigravity-cli";
  antigravityRootDirs = [
    "${antigravitySpec.meta.directories.data}/"
    "${antigravitySpec.meta.directories.config}/"
  ];
  antigravityGlobalSkillPaths = map (loc: scopeRelativeSuffix "scope.personal" loc.path) (
    builtins.filter (
      loc:
      loc.scope == "scope.personal"
      && (loc.manifest_tier or null) == "direct_scan"
      && lib.any (prefix: lib.hasPrefix prefix loc.path) antigravityRootDirs
    ) antigravitySpec.discovery.artifacts."artifact.skills".locations
  );
in
{
  agentProfiles = projectedProfiles // externalProfiles;
  inherit antigravityGlobalSkillPaths;
}
