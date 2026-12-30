# Reconcile repo-local .agents/skills/ from .agents/skills.yaml using the
# pre-built skill catalog (zero Nix evaluations, strictly offline by default).
# Set AGENT_SKILLS_AUTO_FETCH=1 to opt into Tier 3 remote fetching.
# Always returns 0 after warning on catalog misses so `use_flake` completes.
use_skills() {
  local catalog_dir="${AGENT_SKILLS_HM_CATALOG:-${XDG_DATA_HOME:-$HOME/.local/share}/agent-skills-catalog}"
  local manifest=".agents/skills.yaml"
  local fetch_flag="--no-fetch"
  local install_mode="${AGENT_SKILLS_INSTALL_MODE:-@installMode@}"
  if [[ "${AGENT_SKILLS_AUTO_FETCH:-0}" == "1" ]]; then
    fetch_flag="--fetch"
  fi
  watch_file "$manifest"
  if [[ ! -f "$manifest" ]]; then
    return 0
  fi
  if [[ -e "$catalog_dir/catalog.json" ]]; then
    watch_file "$catalog_dir/catalog.json"
  fi
  if ! "@reconciler@/bin/agent-skills-catalog-reconcile" \
    "$fetch_flag" \
    --mode "$install_mode" \
    --manifest "$manifest" \
    --target ".agents/skills" \
    --home-skills "$HOME/.agents/skills"; then
    printf 'direnv: warning: skills catalog reconciliation failed; continuing devShell activation (run `nix run github:nhooey/agent-skills-nix#reconcile` or set `AGENT_SKILLS_AUTO_FETCH=1`)\n' >&2
  fi
  return 0
}

if ! declare -F __agent_skills_orig_use_flake >/dev/null 2>&1 && declare -F use_flake >/dev/null 2>&1; then
  eval "$(declare -f use_flake | sed '1s/^use_flake/__agent_skills_orig_use_flake/')"
  use_flake() {
    __agent_skills_orig_use_flake "$@" || return $?
    watch_file ".agents/skills.yaml"
    if [[ -f ".agents/skills.yaml" ]]; then
      use_skills || true
    fi
  }
fi
