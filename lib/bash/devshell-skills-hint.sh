# shellcheck shell=sh
# Non-fatal devShell onboarding hint for contributors without the Home Manager
# skills catalog. Safe to source in a shellHook or execute directly.
(
  catalog_file="${XDG_DATA_HOME:-$HOME/.local/share}/agent-skills-catalog/catalog.json"
  manifest=".agents/skills.yaml"
  skills_dir=".agents/skills"
  state_file="$skills_dir/.agent-skills-catalog-state.json"

  if [ "${AGENT_SKILLS_NO_HINT:-0}" = "1" ] || [ ! -f "$manifest" ] || [ -e "$catalog_file" ] || [ -f "$state_file" ]; then
    exit 0
  fi

  if [ -d "$skills_dir" ]; then
    for skill_md in "$skills_dir"/*/SKILL.md; do
      if [ -f "$skill_md" ]; then
        exit 0
      fi
    done
  fi

  printf 'hint: %s is present and %s/ is unreconciled; run: nix run github:nhooey/agent-skills-nix#reconcile\n' \
    "$manifest" "$skills_dir" >&2
) || true
