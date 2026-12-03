# Shared canonical and legacy identifiers, derived filenames/env prefixes,
# shell constants, and option-alias helpers for agent-skills-nix.
#
# Kept dependency-free so flake.nix, the activation modules, the flake-parts
# module, and every shell-script builder can import it without passing
# `nixpkgs` or creating import cycles.
let
  name = "agent-skills-nix";
  legacyName = "agent-skill-flake";

  # Convert a lowercase hyphenated identifier into an uppercase underscore
  # environment-variable prefix (e.g. "agent-skills-nix" -> "AGENT_SKILLS_NIX").
  toEnvPrefix =
    builtins.replaceStrings
      [
        "a"
        "b"
        "c"
        "d"
        "e"
        "f"
        "g"
        "h"
        "i"
        "j"
        "k"
        "l"
        "m"
        "n"
        "o"
        "p"
        "q"
        "r"
        "s"
        "t"
        "u"
        "v"
        "w"
        "x"
        "y"
        "z"
        "-"
      ]
      [
        "A"
        "B"
        "C"
        "D"
        "E"
        "F"
        "G"
        "H"
        "I"
        "J"
        "K"
        "L"
        "M"
        "N"
        "O"
        "P"
        "Q"
        "R"
        "S"
        "T"
        "U"
        "V"
        "W"
        "X"
        "Y"
        "Z"
        "_"
      ];

  envPrefix = toEnvPrefix name;
  legacyEnvPrefix = toEnvPrefix legacyName;

  sentinelFile = ".${name}-managed.json";
  legacySentinelFile = ".${legacyName}-managed.json";
  lockFile = ".${name}-lock.json";
  legacyLockFile = ".${legacyName}-lock.json";
  localConfigRelpath = ".config/${name}/config.local.toml";
  legacyLocalConfigRelpath = ".config/${legacyName}/config.local.toml";
  userConfigRelpath = "${name}/config.toml";
  legacyUserConfigRelpath = "${legacyName}/config.toml";
  backupSuffix = ".pre-${name}";
  gitHookName = "${name}-sync";
  legacyGitHookName = "${legacyName}-sync";
  gitHookCommand = "${name} sync-project --from-hook";
  defaultCliOwnerApp = "${name}-local";
  initAppName = "init-${name}";
in
{
  inherit
    name
    legacyName
    envPrefix
    legacyEnvPrefix
    sentinelFile
    legacySentinelFile
    lockFile
    legacyLockFile
    localConfigRelpath
    legacyLocalConfigRelpath
    userConfigRelpath
    legacyUserConfigRelpath
    backupSuffix
    gitHookName
    legacyGitHookName
    gitHookCommand
    defaultCliOwnerApp
    initAppName
    ;

  # Shell definitions sourced by generated bash scripts (via scope-prelude.bash
  # or directly) so shell code derives every canonical and legacy identifier
  # from this file instead of repeating literals.
  shellVars = ''
    TOOL_NAME='${name}'
    LEGACY_TOOL_NAME='${legacyName}'
    ENV_PREFIX='${envPrefix}'
    LEGACY_ENV_PREFIX='${legacyEnvPrefix}'
    SENTINEL_FILE='${sentinelFile}'
    LEGACY_SENTINEL_FILE='${legacySentinelFile}'
    LOCK_FILE='${lockFile}'
    LEGACY_LOCK_FILE='${legacyLockFile}'
    LOCAL_CONFIG_RELPATH='${localConfigRelpath}'
    LEGACY_LOCAL_CONFIG_RELPATH='${legacyLocalConfigRelpath}'
    USER_CONFIG_RELPATH='${userConfigRelpath}'
    LEGACY_USER_CONFIG_RELPATH='${legacyUserConfigRelpath}'
    BACKUP_SUFFIX='${backupSuffix}'
    GIT_HOOK_NAME='${gitHookName}'
    LEGACY_GIT_HOOK_NAME='${legacyGitHookName}'
    GIT_HOOK_COMMAND='${gitHookCommand}'

    # resolve_tool_env <SUFFIX> [default] — read <ENV_PREFIX>_<SUFFIX>, falling
    # back to <LEGACY_ENV_PREFIX>_<SUFFIX>, then [default].
    resolve_tool_env() {
      local suffix=$1 default=''${2:-}
      local primary="''${ENV_PREFIX}_''${suffix}"
      local legacy="''${LEGACY_ENV_PREFIX}_''${suffix}"
      if [ -n "''${!primary:-}" ]; then
        printf '%s' "''${!primary}"
      elif [ -n "''${!legacy:-}" ]; then
        printf '%s' "''${!legacy}"
      else
        printf '%s' "$default"
      fi
    }
  '';

  # Build a list of `lib.mkRenamedOptionModule` imports forwarding each option
  # in `optionNames` from `fromPrefix ++ [ opt ]` to `toPrefix ++ [ opt ]`.
  mkRenamedOptionModules =
    {
      lib,
      fromPrefix,
      toPrefix,
      optionNames,
    }:
    map (opt: lib.mkRenamedOptionModule (fromPrefix ++ [ opt ]) (toPrefix ++ [ opt ])) optionNames;
}
