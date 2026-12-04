# agy — start Antigravity's CLI with the project's Nix-store skills.
#
# TEMPORARY. agent-skill-flake installs project skills as
# `.agents/skills/<name>` symlinks into the Nix store. `agy` skips symlinked
# skill folders inside a repository and refuses any `.agents/skills.json`
# entry outside the workspace, but with `--add-dir <folder>` for each
# folder, a workspace `.agents/skills.json` naming those absolute folders
# loads the skills at their store paths. This wrapper writes that file and
# passes the flags. Remove it once `agy` loads an absolute store-path entry
# from a workspace skills.json without `--add-dir`.
#
# What it does, in order:
#   1. finds the repository root (git's top level, else the current dir);
#   2. takes the parent folder of each `<root>/.agents/skills/*` symlink
#      whose target holds a SKILL.md;
#   3. writes `<root>/.agents/skills.json` atomically with those folders as
#      `entries`, sorted and deduplicated, unless it is unchanged or git
#      tracks it;
#   4. lists `/.agents/skills.json` once in the repository's shared
#      info/exclude, outside any marked block;
#   5. execs the next `agy` on PATH after this program, with
#      `--add-dir <folder>` for each entry, then the original arguments,
#      on macOS setting `SHELL=/bin/zsh` and prepending a per-user shim
#      directory holding only `zsh -> /bin/zsh` to `PATH` (so
#      Antigravity's sandbox-exec resolves `zsh` to `/bin/zsh` instead
#      of a Nix-store zsh that fails with exit 71, without shadowing
#      `bash` or coreutils), through `nix-devshell-cached-exports --exec --`
#      when that tool is on PATH and advertises `--exec` in `--help`.
# Without `.agents/skills/` it execs the real `agy` unchanged.
# Wrapped by scripts/default.nix (writeShellApplication).

die() {
  printf 'agy: %s\n' "$1" >&2
  exit 1
}

# real_agy — the next `agy` on PATH after this program, so an earlier
# wrapper that exec'd us is never re-entered. Falls back to the first
# non-self `agy` on PATH when this program itself isn't on PATH (e.g.
# invoked directly by store path).
real_agy() {
  local self dir candidate seen_self=0 fallback=""
  local -a dirs
  self=$(realpath "${BASH_SOURCE[0]}")
  IFS=: read -r -a dirs <<<"$PATH"
  for dir in "${dirs[@]}"; do
    [ -n "$dir" ] || continue
    candidate="$dir/agy"
    [ -x "$candidate" ] && [ ! -d "$candidate" ] || continue
    if [ "$(realpath "$candidate")" = "$self" ]; then
      seen_self=1
      continue
    fi
    if [ "$seen_self" = 1 ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
    [ -z "$fallback" ] && fallback="$candidate"
  done
  if [ "$seen_self" = 0 ] && [ -n "$fallback" ]; then
    printf '%s\n' "$fallback"
    return 0
  fi
  return 1
}

# in_exclude <file> <line> — whether <line> is in <file> outside any block
# bracketed by `# <name>: begin ...` and `# <name>: end` comment lines.
in_exclude() {
  local file=$1 want=$2 line in_block=0
  [ -f "$file" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
    "# "*": begin"*) in_block=1 ;;
    "# "*": end") in_block=0 ;;
    *)
      [ "$in_block" = 0 ] && [ "$line" = "$want" ] && return 0
      ;;
    esac
  done <"$file"
  return 1
}

# ensure_excluded <root> — lists the skills file in the shared exclude file.
ensure_excluded() {
  local root=$1 common exclude
  common=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0
  [ -n "$common" ] || return 0
  exclude="$common/info/exclude"
  in_exclude "$exclude" "$SKILLS_JSON_LINE" && return 0
  mkdir -p "$common/info"
  if [ -s "$exclude" ] && [ -n "$(tail -c 1 "$exclude")" ]; then
    printf '\n' >>"$exclude"
  fi
  printf '%s\n' "$SKILLS_JSON_LINE" >>"$exclude"
}

# write_skills_json <root> <folder>... — writes the file when its content
# changes, through a temporary file in the same folder.
write_skills_json() {
  local root=$1 file tmp
  shift
  file="$root/.agents/skills.json"
  if git -C "$root" ls-files --error-unmatch -- .agents/skills.json >/dev/null 2>&1; then
    return 0
  fi
  tmp=$(mktemp "$root/.agents/.skills.json.XXXXXX")
  jq -n '{entries: ($ARGS.positional | map({path: .}))}' --args "$@" >"$tmp"
  if [ -f "$file" ] && cmp -s "$tmp" "$file"; then
    rm -f "$tmp"
    return 0
  fi
  chmod 644 "$tmp"
  mv -f "$tmp" "$file"
}

# darwin_zsh_shim_dir — a per-user directory holding only `zsh -> /bin/zsh`.
# Prepended to PATH on macOS so Antigravity's sandbox-exec resolves `zsh` to
# the system /bin/zsh (which Seatbelt permits) instead of a Nix-store zsh
# (exit 71), without shadowing bash or coreutils the way prepending /bin would.
darwin_zsh_shim_dir() {
  local base dir
  base=${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || printf '/tmp')}
  dir="${base%/}/agy-system-zsh-$(id -u)"
  mkdir -p "$dir"
  chmod u=rwx,go= "$dir"
  ln -sfn /bin/zsh "$dir/zsh"
  printf '%s\n' "$dir"
}

SKILLS_JSON_LINE=/.agents/skills.json

main() {
  local root skills_dir link target parent
  local -a folders=()

  root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  skills_dir="$root/.agents/skills"

  if [ -d "$skills_dir" ]; then
    for link in "$skills_dir"/*; do
      [ -L "$link" ] || continue
      target=$(realpath "$link" 2>/dev/null) || continue
      [ -f "$target/SKILL.md" ] || continue
      parent=$(dirname "$target")
      folders+=("$parent")
    done
  fi

  if [ "${#folders[@]}" -gt 0 ]; then
    mapfile -t folders < <(printf '%s\n' "${folders[@]}" | LC_ALL=C sort -u)
    write_skills_json "$root" "${folders[@]}"
    ensure_excluded "$root"
  fi

  local agy help_text zsh_shim_dir flags=() cmd=() folder
  agy=$(real_agy) || die "no other agy on PATH to run"
  for folder in "${folders[@]}"; do
    flags+=(--add-dir "$folder")
  done
  cmd=("$agy" "${flags[@]}" "$@")
  # On macOS, Antigravity's sandbox-exec resolves `zsh` from PATH and rejects
  # execvp() of a Nix-store binary or symlink (exit 71); force SHELL=/bin/zsh
  # and prepend a per-user temp shim directory containing only `zsh -> /bin/zsh`
  # after any devshell PATH setup, leaving bash and other Nix tools unshadowed.
  if [ "$(uname -s)" = "Darwin" ] && [ -x /bin/zsh ]; then
    zsh_shim_dir=$(darwin_zsh_shim_dir)
    # shellcheck disable=SC2016 # Evaluated by /bin/sh -c after devshell PATH setup.
    cmd=(
      /bin/sh -c
      'case "$PATH" in "$1:"*) ;; *) PATH="$1:$PATH" ;; esac; export SHELL=/bin/zsh PATH; shift; exec "$@"'
      _ "$zsh_shim_dir" "${cmd[@]}"
    )
  fi
  if command -v nix-devshell-cached-exports >/dev/null 2>&1 &&
    help_text=$(nix-devshell-cached-exports --help 2>/dev/null) &&
    [[ $help_text == *"--exec"* ]]; then
    exec nix-devshell-cached-exports --exec -- "${cmd[@]}"
  fi
  exec "${cmd[@]}"
}

main "$@"
