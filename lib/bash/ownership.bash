# Shared bash helpers used by reap, reconcile, and uninstall to identify
# which `$target_root` entries are "ours" (built by this agent-skills-nix
# lineage). The check is layered:
#   1. If the symlink target is live, read `.agent-skills-nix-managed.json`
#      (or the legacy sentinel) and verify `managedBy` equals `upstream_url`
#      or an entry in `former_upstream_urls`. This is the strict signal.
#   2. If the symlink target is broken (store path GC'd), fall back to
#      checking for a GC root for <name>: the entry's own directory's
#      record (`agent-skills/targets/<tag>/<name>`, see gc_record_path),
#      its legacy shared record (`claude-skills/targets/<tag>/<name>`),
#      its flat root (`claude-skill-<tag>-<name>`), or the legacy shared
#      `claude-skill-<name>`. This is a naming-convention
#      signal — single-lineage assumption: a user with forks of
#      agent-skills-nix could see false-positives across lineages.
#   3. If the symlink target is broken and no GC root names it, accept a
#      lock entry written before installs recorded `managedBy`: the
#      directory's lock lists <name> with no `managedBy`, and the link
#      points into that entry's `storePath`, a missing
#      `/nix/store/*-agent-skill-*` or `/nix/store/*-claude-skill-*` path.

# is_ours_live  $entry  $upstream_url
# Returns 0 if the symlink is alive AND its sentinel's `managedBy` matches
# `upstream_url` or any entry in the `former_upstream_urls` array.
is_ours_live() {
  local entry="$1" upstream="$2" sentinel managed_by former
  [ -L "$entry" ] || return 1
  [ -e "$entry" ] || return 1
  sentinel=$(find_sentinel_file "$entry") || return 1
  managed_by=$(jq -r '.managedBy // empty' "$sentinel" 2>/dev/null) || return 1
  [ -n "$managed_by" ] || return 1
  if [ "$managed_by" = "$upstream" ]; then
    return 0
  fi
  if declare -p former_upstream_urls >/dev/null 2>&1; then
    for former in "${former_upstream_urls[@]}"; do
      if [ "$managed_by" = "$former" ]; then
        return 0
      fi
    done
  fi
  return 1
}

# is_ours_broken  $entry  $gcroots_dir
# Returns 0 if the symlink target is missing AND a GC root for it exists
# (the naming-convention fallback), or the lock holds a pre-`managedBy`
# entry for it (is_ours_broken_by_lock). Best-effort.
is_ours_broken() {
  local entry="$1" gcroots_dir="$2" name root tag
  [ -L "$entry" ] || return 1
  [ -e "$entry" ] && return 1
  name=$(basename "$entry")
  tag=$(gc_root_tag_for "$(dirname "$entry")")
  for root in \
    "$(gc_record_path "$name" "$tag")" \
    "$(legacy_gc_record_path "$name" "$tag")" \
    "$(flat_gc_root_path "$name" "$tag")" \
    "$(legacy_gc_root_path "$name")"; do
    if [ -L "$root" ] || [ -e "$root" ]; then
      return 0
    fi
  done
  is_ours_broken_by_lock "$entry"
}

# is_ours_broken_by_lock  $entry
# Returns 0 if the lock in the entry's directory lists it with no
# `managedBy` and a `storePath` that is a missing agent-skill or
# claude-skill store path, and the link points into that store path.
is_ours_broken_by_lock() {
  local entry="$1" lock name store_path target
  lock="$(dirname "$entry")/$LOCK_FILE"
  if [ ! -f "$lock" ]; then
    # Legacy lock filename fallback for targets not yet migrated.
    lock="$(dirname "$entry")/$LEGACY_LOCK_FILE"
  fi
  [ -f "$lock" ] || return 1
  name=$(basename "$entry")
  store_path=$(jq -r --arg n "$name" '
    .skills[$n] // empty
    | select((.managedBy // "") == "")
    | .storePath // empty' "$lock" 2>/dev/null) || return 1
  case "$store_path" in
  /nix/store/*-agent-skill-* | /nix/store/*-claude-skill-*) ;;
  *) return 1 ;;
  esac
  [ -e "$store_path" ] && return 1
  target=$(readlink "$entry")
  case "$target" in
  "$store_path" | "$store_path"/*) return 0 ;;
  esac
  return 1
}
