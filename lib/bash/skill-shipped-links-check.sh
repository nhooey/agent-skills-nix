# skill-shipped-links-check: verify every local Markdown link in shipped
# SKILL.md and shipped reference/companion Markdown files resolves inside the
# packaged skill output. Needs coreutils, findutils, jq, and lychee.

usage() {
  cat <<'EOF'
Usage: skill-shipped-links-check [OPTIONS] <SKILLS_PATH...>

Verifies offline that every local Markdown link in shipped SKILL.md and shipped
reference/companion Markdown files resolves inside each packaged skill output.

Options:
  --ignore-pattern <regex>  Regex matching link targets to ignore (repeatable).
  -h, --help                Show this help text and exit.
EOF
}

ignore_patterns=()
targets=()

while [ $# -gt 0 ]; do
  case $1 in
  --ignore-pattern)
    [ $# -ge 2 ] || {
      echo "skill-shipped-links-check: --ignore-pattern requires an argument" >&2
      exit 2
    }
    ignore_patterns+=("$2")
    shift 2
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  -*)
    echo "skill-shipped-links-check: unknown option $1" >&2
    usage >&2
    exit 2
    ;;
  *)
    targets+=("$1")
    shift
    ;;
  esac
done

if [ ${#targets[@]} -eq 0 ]; then
  echo "skill-shipped-links-check: pass at least one skill directory or package path" >&2
  usage >&2
  exit 2
fi

# Collect packaged skill directories.
skill_dirs=()
for raw_target in "${targets[@]}"; do
  dir=${raw_target%/}
  if [ ! -d "$dir" ]; then
    echo "skill-shipped-links-check: directory not found: $raw_target" >&2
    exit 2
  fi
  if [ -f "$dir/SKILL.md" ]; then
    skill_dirs+=("$dir")
    continue
  fi
  scan_root=$dir
  if [ -d "$dir/share/agent-skills" ]; then
    scan_root="$dir/share/agent-skills"
  fi
  while IFS= read -r -d '' md; do
    skill_dirs+=("$(dirname "$md")")
  done < <(find -L "$scan_root" -name SKILL.md -type f -print0 | LC_ALL=C sort --zero-terminated)
done

if [ ${#skill_dirs[@]} -eq 0 ]; then
  echo "skill-shipped-links-check: no shipped skills found under given paths" >&2
  exit 1
fi

ignore_json=$(
  if [ ${#ignore_patterns[@]} -eq 0 ]; then
    printf '[]'
  else
    printf '%s\n' "${ignore_patterns[@]}" | jq --raw-input --slurp 'split("\n") | map(select(length > 0))'
  fi
)

work=$(mktemp -d)
cleanup() {
  chmod -R u+w "$work" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

problems=()
checked_files=0

for skill_dir in "${skill_dirs[@]}"; do
  skill=$(basename "$skill_dir")
  parent=$(mktemp -d "$work/root.XXXXXX")
  empty=$(mktemp -d "$work/empty.XXXXXX")
  report_file=$(mktemp "$work/lychee.XXXXXX.json")

  # Copy with -RL so symlinked aggregate envs dereference cleanly into an
  # isolated copy of this single skill with no siblings beside it.
  cp -RL "$skill_dir" "$parent/$skill"
  parent=$(cd "$parent" && pwd -P)

  md_files=()
  while IFS= read -r -d '' md; do
    md_files+=("$md")
  done < <(find "$parent/$skill" -type f -name '*.md' -print0 | LC_ALL=C sort --zero-terminated)

  if [ ${#md_files[@]} -eq 0 ]; then
    problems+=("$skill: has no shipped Markdown files (shipped-links)")
    continue
  fi
  checked_files=$((checked_files + ${#md_files[@]}))

  status=0
  (
    cd "$empty"
    lychee --offline --no-progress --verbose --format json --output "$report_file" "${md_files[@]}" >/dev/null 2>&1
  ) || status=$?
  if [ "$status" != 0 ] && [ "$status" != 2 ]; then
    echo "skill-shipped-links-check: lychee failed with status $status on $skill" >&2
    exit 2
  fi

  out=$(jq -r \
    --arg skill "$skill" \
    --arg parent "$parent" \
    --argjson ignores "$ignore_json" '
    def rel_src($s): ($s | ltrimstr("\($parent)/\($skill)/"));
    def is_ignored($u): any($ignores[]; . as $re | ($u | test($re)));
    def file_path($u): ($u | ltrimstr("file://") | split("#")[0]);
    (
      .error_map // {} | to_entries[] | .key as $src | .value[]
      | (.url | tostring) as $raw_url
      | select(is_ignored($raw_url) | not)
      | file_path($raw_url) as $path
      | if ($path | startswith("\($parent)/\($skill)/")) then
          ($path | ltrimstr("\($parent)/\($skill)/")) as $rel
          | select(is_ignored($rel) | not)
          | "\($skill): \(rel_src($src)) links to \($rel), which is not in the shipped skill (shipped-links)"
        elif ($path | startswith("\($parent)/")) then
          ($path | ltrimstr("\($parent)/")) as $rel_out
          | "\($skill): \(rel_src($src)) links to ../\($rel_out), outside the shipped skill (shipped-links)"
        else
          "\($skill): \(rel_src($src)) has a link that does not resolve inside the shipped skill: \($path) (\(.status.text)) (shipped-links)"
        end
    ),
    (
      .success_map // {} | to_entries[] | .key as $src | .value[]
      | (.url | tostring) as $raw_url
      | select($raw_url | startswith("file://"))
      | select(is_ignored($raw_url) | not)
      | file_path($raw_url) as $path
      | select(($path != "\($parent)/\($skill)") and (($path | startswith("\($parent)/\($skill)/")) | not))
      | "\($skill): \(rel_src($src)) links to \($path), outside the shipped skill (shipped-links)"
    )
  ' "$report_file")

  if [ -n "$out" ]; then
    while IFS= read -r line; do
      [ -n "$line" ] && problems+=("$line")
    done <<<"$out"
  fi
done

if [ ${#problems[@]} -gt 0 ]; then
  printf '%s\n' "${problems[@]}"
  exit 1
fi

printf 'skill-shipped-links: %d skill(s) (%d Markdown file(s)) passed\n' \
  "${#skill_dirs[@]}" "$checked_files"
