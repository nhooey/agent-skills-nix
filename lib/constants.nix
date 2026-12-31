# Shared canonical identifiers, derived filenames/env prefixes, and shell
# constants for agent-skills-nix.
#
# Kept dependency-free so flake.nix, the activation modules, the flake-parts
# module, and every shell-script builder can import it without passing
# `nixpkgs` or creating import cycles.
let
  name = "agent-skills-nix";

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

  sentinelFile = ".${name}-managed.json";
  lockFile = ".${name}-lock.json";
  localConfigRelpath = ".config/${name}/config.local.toml";
  userConfigRelpath = "${name}/config.toml";
  backupSuffix = ".pre-${name}";
  gitHookName = "${name}-sync";
  gitHookCommand = "${name} sync-project --from-hook";
  defaultCliOwnerApp = "${name}-local";
  initAppName = "init-${name}";
in
{
  inherit
    name
    envPrefix
    sentinelFile
    lockFile
    localConfigRelpath
    userConfigRelpath
    backupSuffix
    gitHookName
    gitHookCommand
    defaultCliOwnerApp
    initAppName
    ;

  # Shell definitions sourced by generated bash scripts (via scope-prelude.bash
  # or directly) so shell code derives every canonical identifier from this
  # file instead of repeating literals.
  shellVars = ''
    TOOL_NAME='${name}'
    ENV_PREFIX='${envPrefix}'
    SENTINEL_FILE='${sentinelFile}'
    LOCK_FILE='${lockFile}'
    LOCAL_CONFIG_RELPATH='${localConfigRelpath}'
    USER_CONFIG_RELPATH='${userConfigRelpath}'
    BACKUP_SUFFIX='${backupSuffix}'
    GIT_HOOK_NAME='${gitHookName}'
    GIT_HOOK_COMMAND='${gitHookCommand}'

    # resolve_tool_env <SUFFIX> [default] — read <ENV_PREFIX>_<SUFFIX>,
    # falling back to [default].
    resolve_tool_env() {
      local suffix=$1 default=''${2:-}
      local primary="''${ENV_PREFIX}_''${suffix}"
      if [ -n "''${!primary:-}" ]; then
        printf '%s' "''${!primary}"
      else
        printf '%s' "$default"
      fi
    }
  '';
}
