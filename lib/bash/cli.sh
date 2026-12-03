# cli.sh — the `agent-skills-nix` command: `apply` and `sync-project`.
#
# Injected by the Nix wrapper (lib/internal.nix mkCli), before this file:
#   scopePrelude       app_name, personal_suffix, project_suffix, scope.bash
#   owner_app          the reconcile owner of the skills sync-project installs
#   upstream_url       this lineage's managedBy URL
#   project_link       the profile's project-scope link (.claude/skills)
#   reconcile_script   store path of reconcile.sh, sourced by sync-project
#   shipped_defaults_file  store path of lib/config/defaults.toml
# and the sourced modules config.bash, apply.bash, ownership.bash,
# lock.bash and project-layout.bash.

cli_usage() {
  cat <<EOF
Usage: $TOOL_NAME <command> [options]

Commands:
  apply          Apply the user-global config: write each agent's settings
                 (claude-code: trusted-dirs into permissions.additionalDirectories
                 of ~/.claude/settings.json) and register the git config hook
                 that runs \`sync-project --from-hook\` after a checkout.
  sync-project   Install the current repo's configured skills into
                 <repo-root>/$project_suffix and remove the ones it installed
                 that are no longer configured.
  config show    Print the user-global config merged over the shipped
                 defaults, as JSON. With --defaults, print the shipped
                 defaults file, which lists and explains every setting.
  help           Show this help and exit.

sync-project options:
  --from-hook           Run as git's post-checkout hook: act only on a branch
                        checkout (including clone and worktree add), print at
                        most two lines, and always exit 0. Implies
                        --ignore-local.
  --ignore-local        Read only the user-global config, never the
                        checkout's own $LOCAL_CONFIG_RELPATH.
  --gcroots-dir=<path>  Override the per-user GC-roots dir
                        (default: /nix/var/nix/gcroots/per-user/\$USER).

Files:
  $shipped_defaults_file
      shipped defaults: every setting and its default (config show --defaults)
  $(global_config_file)
      user-global: [defaults], [repo."<host>/<owner>/<name>"], [agents.<agent>]
  <repo-root>/$LOCAL_CONFIG_RELPATH
      in-checkout override of the repo's table; never committed

Each file names only what it changes; a key the shipped defaults don't
have is an error. Precedence: the local file > the user-global repo entry
> [defaults] > the shipped defaults. The
local file replaces the repo entry unless it has a \`merge\` table; see the
README's "User config" section.
EOF
}

# load_global_config — the user-global config, validated and merged over
# the shipped defaults, as JSON. With no user-global file, the shipped
# defaults alone.
load_global_config() {
  local file shipped global='{}'
  shipped=$(read_shipped_defaults) || {
    printf '%s: could not read the shipped defaults %s\n' "$TOOL_NAME" "$shipped_defaults_file" >&2
    return 1
  }
  file=$(resolve_global_config_file)
  if [ -f "$file" ]; then
    global=$(read_toml "$file") || {
      printf '%s: could not read %s\n' "$TOOL_NAME" "$file" >&2
      return 1
    }
  else
    printf '%s: no config at %s; using the shipped defaults\n' "$TOOL_NAME" "$file" >&2
  fi
  validate_config "$shipped" "$global" null "$file" || return 1
  merge_over_defaults "$shipped" "$global"
}

cmd_config() {
  local arg sub=${1:-} defaults=0
  shift || true
  if [ "$sub" != show ]; then
    printf '%s config: expected `show`, got: %s\n' "$TOOL_NAME" "${sub:-nothing}" >&2
    return 2
  fi
  for arg in "$@"; do
    case "$arg" in
    --defaults) defaults=1 ;;
    -h | --help)
      cli_usage
      return 0
      ;;
    *)
      printf '%s config show: unexpected argument: %s\n' "$TOOL_NAME" "$arg" >&2
      return 2
      ;;
    esac
  done
  if [ "$defaults" = 1 ]; then
    cat "$shipped_defaults_file"
  else
    load_global_config
  fi
}

cmd_apply() {
  local arg config rc=0
  for arg in "$@"; do
    case "$arg" in
    -h | --help)
      cli_usage
      return 0
      ;;
    *)
      printf '%s apply: unexpected argument: %s\n' "$TOOL_NAME" "$arg" >&2
      return 2
      ;;
    esac
  done

  config=$(load_global_config) || return 1
  apply_agents "$config" || rc=1
  register_git_hook || rc=1
  return "$rc"
}

# skills_in_output <store-path> — the skill names a built output provides:
# each <out>/share/agent-skills/<name>/ (or legacy share/claude-skills/<name>/)
# holding a SKILL.md.
skills_in_output() {
  local out=$1 subdir dir
  for subdir in "$SKILLS_SHARE_SUBDIR" "$LEGACY_SKILLS_SHARE_SUBDIR"; do
    for dir in "$out/$subdir"/*/; do
      [ -f "$dir/SKILL.md" ] && basename "$dir"
    done
  done | LC_ALL=C sort -u
  return 0
}

# build_installable <installable> <repo-root> — print the store path(s) of
# a skills entry. A /nix/store path is used as it is; anything else is a
# flake installable, built with `nix build` from the repo root (so a
# relative `path:./…` ref resolves against the repo).
build_installable() {
  local inst=$1 root=$2
  case "$inst" in
  /nix/store/*)
    if [ ! -e "$inst" ]; then
      printf '%s: %s does not exist\n' "$TOOL_NAME" "$inst" >&2
      return 1
    fi
    printf '%s\n' "$inst"
    ;;
  *)
    if ! command -v nix >/dev/null 2>&1; then
      printf '%s: nix is not on PATH; it is needed to build %s\n' "$TOOL_NAME" "$inst" >&2
      return 1
    fi
    (cd "$root" && nix --extra-experimental-features 'nix-command flakes' \
      build --no-link --print-out-paths "$inst") || {
      printf '%s: could not build %s\n' "$TOOL_NAME" "$inst" >&2
      return 1
    }
    ;;
  esac
}

# sync_project_run [--ignore-local] [--gcroots-dir=<path>] — the work behind
# sync-project.
sync_project_run() {
  local root origin key gfile lfile lrel shipped global local_json resolved origin_kind source_label
  local inst out name outs names count ignore_local=0
  if [ "${1:-}" = "--ignore-local" ]; then
    ignore_local=1
    shift
  fi
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  root=$(git rev-parse --show-toplevel)
  origin=$(git -C "$root" remote get-url origin 2>/dev/null) || return 0
  [ -n "$origin" ] || return 0
  key=$(normalize_origin "$origin")

  gfile=$(resolve_global_config_file)
  # A checkout's local file is the repository's to write: a cloned
  # repository can commit one naming its own flake, and the post-checkout
  # hook would then build that code on `git clone`. Hook mode reads only
  # the user-global config, which the user wrote.
  if [ "$ignore_local" = 0 ]; then
    lfile=$(resolve_local_config_file "$root")
    lrel=${lfile#"$root"/}
  else
    lfile=""
    lrel=$LOCAL_CONFIG_RELPATH
  fi
  [ -f "$gfile" ] || [ -f "$lfile" ] || return 0
  shipped=$(read_shipped_defaults) || {
    printf '%s: could not read the shipped defaults %s\n' "$TOOL_NAME" "$shipped_defaults_file" >&2
    return 1
  }
  global=$(read_toml_if_present "$gfile") || {
    printf '%s: could not read %s\n' "$TOOL_NAME" "$gfile" >&2
    return 1
  }
  local_json=$(read_toml_if_present "$lfile") || {
    printf '%s: could not read %s\n' "$TOOL_NAME" "$lfile" >&2
    return 1
  }
  validate_config "$shipped" "$global" "$local_json" "$gfile" "$lrel" || return 1
  resolved=$(resolve_repo_config "$global" "$local_json" "$key" "$shipped") || return 1
  [ "$(jq -r .found <<<"$resolved")" = "true" ] || return 0

  if [ -d "$root/skills-devshell" ]; then
    printf '%s: skipped %s: its skills-devshell/ owns project skills\n' "$TOOL_NAME" "$root"
    return 0
  fi

  origin_kind=$(jq -r '.skillsOrigin // empty' <<<"$resolved")
  case "$origin_kind" in
  local) source_label="local: $lrel" ;;
  user-global) source_label="user-global: $gfile [repo.\"$key\"]" ;;
  "user-global defaults") source_label="user-global: $gfile [defaults]" ;;
  "shipped defaults")
    printf '%s: no skills configured for %s; nothing to do\n' "$TOOL_NAME" "$key"
    return 0
    ;;
  esac

  declare -a skills_list=()
  declare -A provider=()
  while IFS= read -r inst; do
    outs=$(build_installable "$inst" "$root") || return 1
    count=0
    while IFS= read -r out; do
      [ -n "$out" ] || continue
      names=$(skills_in_output "$out")
      while IFS= read -r name; do
        [ -n "$name" ] || continue
        if [ -n "${provider[$name]+x}" ]; then
          printf '%s: skill %s is provided by both %s and %s\n' \
            "$TOOL_NAME" "$name" "${provider[$name]}" "$inst" >&2
          return 1
        fi
        provider[$name]=$inst
        skills_list+=("$name:$out")
        printf 'skill %s <- %s (%s)\n' "$name" "$inst" "$source_label"
        count=$((count + 1))
      done <<<"$names"
    done <<<"$outs"
    if [ "$count" = 0 ]; then
      printf '%s: %s provides no skills (no %s/<name>/SKILL.md)\n' "$TOOL_NAME" "$inst" "$SKILLS_SHARE_SUBDIR" >&2
      return 1
    fi
  done < <(jq -r '.effective.skills[]' <<<"$resolved")

  cd "$root"
  # shellcheck disable=SC1090 # reconcile_script is a store path set by the wrapper
  source "$reconcile_script" --scope=project "$@"
  # linked_skills is set by reconcile.sh: the declared skills it linked,
  # leaving out any whose path holds the project's own file.
  printf '%s: %d project skill(s) in sync in %s/%s (%s)\n' \
    "$TOOL_NAME" "${#linked_skills[@]}" "$root" "$project_suffix" "$source_label"
}

cmd_sync_project() {
  local arg from_hook=0 out last rc
  local -a pass=() positional=() local_flag=()
  for arg in "$@"; do
    case "$arg" in
    -h | --help)
      cli_usage
      return 0
      ;;
    --from-hook) from_hook=1 ;;
    --ignore-local) local_flag=(--ignore-local) ;;
    --gcroots-dir=*) pass+=("$arg") ;;
    *) positional+=("$arg") ;;
    esac
  done

  if [ "$from_hook" = 0 ]; then
    if [ ${#positional[@]} -gt 0 ]; then
      printf '%s sync-project: unexpected argument: %s\n' "$TOOL_NAME" "${positional[0]}" >&2
      return 2
    fi
    sync_project_run "${local_flag[@]}" "${pass[@]}"
    return
  fi

  # post-checkout passes <old-head> <new-head> <flag>; flag 1 is a branch
  # checkout (clone and `git worktree add` included), 0 a file checkout.
  [ "${positional[2]:-}" = "1" ] || return 0
  # A separate process, so errexit applies to the work while this side
  # turns any failure into a short note and exit 0.
  if out=$("$0" sync-project --ignore-local "${pass[@]}" 2>&1); then
    last=$(grep -v '^[[:space:]]*$' <<<"$out" | tail -n 1 || true)
    [ -z "$last" ] || printf '%s\n' "$last"
  else
    rc=$?
    last=$(grep -v '^[[:space:]]*$' <<<"$out" | tail -n 1 || true)
    printf '%s: sync-project failed (exit %d): %s\n' "$TOOL_NAME" "$rc" "${last:-no output}"
    printf '  Run `%s sync-project` in %s for details.\n' "$TOOL_NAME" "$PWD"
  fi
  return 0
}

case "${1:-}" in
config)
  shift
  cmd_config "$@"
  ;;
apply)
  shift
  cmd_apply "$@"
  ;;
sync-project)
  shift
  # Never fail a git command: a hook run exits 0 whatever happens.
  case " $* " in
  *" --from-hook "*) cmd_sync_project "$@" || true ;;
  *) cmd_sync_project "$@" ;;
  esac
  ;;
help | -h | --help)
  cli_usage
  ;;
"")
  cli_usage >&2
  exit 2
  ;;
*)
  printf '%s: unknown command: %s\n' "$TOOL_NAME" "$1" >&2
  printf '  See `%s --help` for usage.\n' "$TOOL_NAME" >&2
  exit 2
  ;;
esac
