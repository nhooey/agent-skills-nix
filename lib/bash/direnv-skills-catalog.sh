# Reconcile repo-local .agents/skills/ from .agents/skills.yaml using the
# pre-built skill catalog (zero Nix evaluations, strictly offline).
use_skills() {
  local catalog_dir="${XDG_DATA_HOME:-$HOME/.local/share}/agent-skills-catalog"
  local manifest=".agents/skills.yaml"
  watch_file "$manifest"
  if [[ ! -f "$manifest" ]]; then
    return 0
  fi
  if [[ -e "$catalog_dir/catalog.json" ]]; then
    watch_file "$catalog_dir/catalog.json"
  fi
  "@reconciler@/bin/agent-skills-catalog-reconcile" \
    --no-fetch \
    --manifest "$manifest" \
    --target ".agents/skills" \
    --home-skills "$HOME/.agents/skills"
}

if ! declare -F __agent_skills_orig_use_flake >/dev/null 2>&1 && declare -F use_flake >/dev/null 2>&1; then
  eval "$(declare -f use_flake | sed '1s/^use_flake/__agent_skills_orig_use_flake/')"
  use_flake() {
    __agent_skills_orig_use_flake "$@" || return $?
    watch_file ".agents/skills.yaml"
    if [[ -f ".agents/skills.yaml" ]]; then
      use_skills || return $?
    fi
  }
fi
