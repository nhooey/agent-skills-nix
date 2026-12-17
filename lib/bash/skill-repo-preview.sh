# skill-repo-preview: read-only preview of all packaged skills in a skill repo
# flake built with `lib.mkSkillRepoFlake`. Expects SKILLS_ENV and REPO_AGG_NAME.

usage() {
  cat <<'EOF'
Usage: skill-repo-preview

Lists every packaged skill in this repository's aggregate skills bundle along
with its frontmatter description, Nix store path, and shipped files.
EOF
}

case "${1:-}" in
-h | --help)
  usage
  exit 0
  ;;
"") ;;
*)
  echo "skill-repo-preview: unexpected argument: $1" >&2
  usage >&2
  exit 2
  ;;
esac

skills_root="${SKILLS_ENV}/share/agent-skills"
if [ ! -d "$skills_root" ]; then
  echo "skill-repo-preview: skills bundle directory not found: $skills_root" >&2
  exit 1
fi

printf 'Skill bundle: %s\n' "${REPO_AGG_NAME:-default}"
printf 'Store path:   %s\n\n' "$SKILLS_ENV"

count=0
shopt -s nullglob
for dir in "$skills_root"/*; do
  [ -d "$dir" ] || continue
  [ -f "$dir/SKILL.md" ] || continue
  skill=$(basename "$dir")
  desc=$(yq --front-matter=extract --output-format=json '.description // ""' "$dir/SKILL.md" | jq -r '.')
  real_dir=$(readlink -f "$dir")
  printf '• %s\n' "$skill"
  if [ -n "$desc" ]; then
    printf '  description: %s\n' "$desc"
  fi
  printf '  store:       %s\n' "$real_dir"
  printf '  files:\n'
  while IFS= read -r rel; do
    printf '    - %s\n' "$rel"
  done < <(cd "$real_dir" && find -L . -type f ! -name '.*-managed.json' -printf '%P\n' | LC_ALL=C sort)
  printf '\n'
  count=$((count + 1))
done
shopt -u nullglob

printf '%d packaged skill(s). Run '\''nix run .#install -- --scope=personal'\'' (or '\''--scope=project'\'') to install.\n' "$count"
