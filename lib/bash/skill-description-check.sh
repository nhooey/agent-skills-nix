# skill-description-check: every skill's SKILL.md frontmatter, its
# description, its relative links, and orphan layer files. Run by
# `checks.<system>.skill-description` (lib/skill-checks.nix), which writes
# the settings file. Needs coreutils, findutils, gnugrep, jq, yq-go and lychee.

usage() {
  cat <<'EOF'
Usage: skill-description-check --settings <settings.json> <skills-dir>

Checks every skill folder under <skills-dir>, each rule named in brackets:

- <skills-dir> holds a skill folder [skills-exist];
- the folder name is lowercase words joined by hyphens, at most 64
  characters [folder-name];
- it holds a SKILL.md [skill-md] that opens with a frontmatter block
  between `---` lines, which is a YAML mapping [frontmatter];
- the frontmatter's `name` is the folder name [name];
- its `description` is a single-line, non-empty string of at most 1,024
  characters, with no YAML block scalar (`>`, `|`) or embedded newline
  [description];
- its `description` stays within `max-chars` (default 150) and `max-words`
  (default 20) when non-zero [description-budget];
- with `terse-trigger-lint` on, its `description` avoids multi-sentence
  "Covers ..." inventories and "whenever" / "every" always-on phrasing
  [trigger-phrasing];
- a skill in the `trigger-first` setting has a description that opens on
  `trigger-first-prefix` and stays within 500 characters, and each name
  in that setting is a skill's [trigger-first];
- with `skill-flake` on, the skill's own flake.nix builds it with
  mkSkillFlake under its folder name [skill-flake];
- with `relative-links` on, every relative link in SKILL.md outside a
  code block names a file inside the skill's folder [relative-links];
- with `orphan-layer-files` on, every `.md` file under `harness/` or
  `model-tiers/` is linked from SKILL.md [orphan-layer-files].

<settings.json> holds the merged settings and what lib/skill-checks.nix
read from the repository. Prints one line per problem,
"<skill>: <problem> (<rule>)", and exits 1 when there is any.
EOF
}

settings=
skills=
while [ $# -gt 0 ]; do
  case $1 in
  --settings)
    settings=${2-}
    shift 2 || shift
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  -*)
    echo "skill-description-check: unknown option $1" >&2
    usage >&2
    exit 2
    ;;
  *)
    [ -z "$skills" ] || {
      usage >&2
      exit 2
    }
    skills=$1
    shift
    ;;
  esac
done
if [ -z "$settings" ] || [ -z "$skills" ]; then
  usage >&2
  exit 2
fi

# Each command substitution is assigned before use, so a failing command
# stops the check under errexit rather than reading as "no problem".
description_settings=$(jq -c .description "$settings")
skill_flakes=$(jq -c '.repository."skill-flakes"' "$settings")
skill_flake=$(jq -r '."skill-flake"' <<<"$description_settings")
relative_links=$(jq -r '."relative-links"' <<<"$description_settings")
orphan_layer_files=$(jq -r 'if has("orphan-layer-files") then ."orphan-layer-files" else true end' <<<"$description_settings")
trigger_first=$(jq -r '."trigger-first"[]' <<<"$description_settings")
work=$(mktemp -d)

problems=()
# add_problems <text>: each line of the text, none for empty text.
add_problems() {
  local found=()
  [ -z "$1" ] || mapfile -t found <<<"$1"
  problems+=("${found[@]}")
}

# read_line <file> <1-based line number>: prints that line without a trailing CR.
read_line() {
  local file=$1 target=$2 i=0 line
  while IFS= read -r line || [ -n "$line" ]; do
    i=$((i + 1))
    if [ "$i" -eq "$target" ]; then
      printf '%s\n' "${line%$'\r'}"
      return
    fi
  done <"$file"
}

# frontmatter_problems <skill> <desc_style> <desc_single_line>: the problems
# with the frontmatter JSON on stdin, one line each.
frontmatter_problems() {
  jq -r --arg skill "$1" --arg desc_style "$2" --argjson desc_single_line "$3" --argjson settings "$description_settings" '
    def problem($what; $rule): "\($skill): \($what) (\($rule))";
    if type != "object" then
      problem("frontmatter is \({"null": "empty", "array": "a list"}[type] // "a \(type)"), not a mapping"; "frontmatter")
    else
      (if .name != $skill then
        problem("frontmatter name is \(.name | tojson), not the folder name"; "name")
      else empty end),
      (.description as $d
      | if $d == null then problem("frontmatter has no description"; "description")
        elif ($d | type) != "string" then problem("description is \($d | tojson), not a string"; "description")
        elif ($d | test("^\\s*$")) then problem("description is empty"; "description")
        else
          (if $desc_style == "folded" or $desc_style == "literal" then
            problem("description uses a YAML \($desc_style) block scalar; it must be a single line"; "description")
          elif ($d | test("[\\r\\n]")) then
            problem("description contains a newline; it must be a single line"; "description")
          elif $desc_single_line | not then
            problem("description spans multiple lines; it must be a single line"; "description")
          else empty end),
          (if ($d | length) > 1024 then
            problem("description is \($d | length) characters, over 1024"; "description")
          else empty end),
          (($settings."max-chars" // 0) as $max_chars
          | if $max_chars > 0 and ($d | length) > $max_chars and ($d | length) <= 1024 then
            problem("description is \($d | length) characters, over max-chars \($max_chars)"; "description-budget")
          else empty end),
          (($settings."max-words" // 0) as $max_words
          | ($d | gsub("^\\s+|\\s+$"; "") | split("\\s+"; "") | length) as $words
          | if $max_words > 0 and $words > $max_words then
            problem("description is \($words) words, over max-words \($max_words)"; "description-budget")
          else empty end),
          (if ($settings."terse-trigger-lint" // false) then
            (if ($d | test("(^|[.!?]\\s+)Covers\\b"; "i")) then
              problem("description uses a \"Covers ...\" inventory; keep it terse and trigger-focused"; "trigger-phrasing")
            else empty end),
            (if ($d | test("\\bwhenever\\b"; "i")) then
              problem("description uses always-on \"whenever\" phrasing; name a specific trigger instead"; "trigger-phrasing")
            else empty end),
            (if ($d | test("\\bevery\\b"; "i")) then
              problem("description uses always-on \"every\" phrasing; name a specific trigger instead"; "trigger-phrasing")
            else empty end)
          else empty end),
          (if any($settings."trigger-first"[]; . == $skill) then
            (if ($d | startswith($settings."trigger-first-prefix")) then empty else
              problem("description does not open on \($settings."trigger-first-prefix" | tojson), saying when to load the skill"; "trigger-first")
            end),
            (if ($d | length) > 500 then
              problem("description is \($d | length) characters, over the trigger-first 500"; "trigger-first")
            else empty end)
          else empty end)
        end)
    end'
}

# link_problems <skill> <skill folder>: lychee's offline check of SKILL.md's
# links, in a copy of the skill alone, so a link out of the skill finds no
# file. lychee runs from an empty folder, so no lychee.toml or .lycheeignore
# a skill ships configures it, and leaves out links in code blocks and code
# spans. Also checks for orphan `.md` files under `harness/` and `model-tiers/`
# when `orphan-layer-files` is enabled.
link_problems() {
  local skill=$1 parent empty report_file status=0
  parent=$(mktemp -d "$work/links.XXXXXX")
  empty=$(mktemp -d "$work/empty.XXXXXX")
  report_file=$(mktemp "$work/lychee.XXXXXX.json")
  cp -R "$2" "$parent/$skill"
  parent=$(cd "$parent" && pwd -P)
  (cd "$empty" && lychee --offline --no-progress --verbose --format json --output "$report_file" "$parent/$skill/SKILL.md" >/dev/null 2>&1) || status=$?
  if [ "$status" != 0 ] && [ "$status" != 2 ]; then
    echo "skill-description-check: lychee failed with status $status on $skill" >&2
    exit 2
  fi
  if [ "$relative_links" = true ]; then
    jq -r --arg skill "$skill" --arg parent "$parent" '
      .error_map[]?[]
      | (.url | ltrimstr("file://")) as $path
      | if ($path | startswith("\($parent)/\($skill)/")) then
          "\($skill): SKILL.md links to \($path | ltrimstr("\($parent)/\($skill)/")), which is not in the skill (relative-links)"
        elif ($path | startswith("\($parent)/")) then
          "\($skill): SKILL.md links to ../\($path | ltrimstr("\($parent)/")), outside the skill (relative-links)"
        else
          "\($skill): SKILL.md has a link that names no file in the skill: \(.status.text) (relative-links)"
        end
    ' "$report_file"
  fi
  if [ "$orphan_layer_files" = true ]; then
    local layer_dirs=() layer_files_list=""
    [ -d "$parent/$skill/harness" ] && layer_dirs+=("harness")
    [ -d "$parent/$skill/model-tiers" ] && layer_dirs+=("model-tiers")
    if [ ${#layer_dirs[@]} -gt 0 ]; then
      layer_files_list=$(cd "$parent/$skill" && find "${layer_dirs[@]}" -type f -name '*.md' -print | LC_ALL=C sort)
      if [ -n "$layer_files_list" ]; then
        jq -r --arg skill "$skill" --arg parent "$parent" --arg files "$layer_files_list" '
          ([.success_map[]?[] | .url | ltrimstr("file://") | split("#")[0] | ltrimstr("\($parent)/\($skill)/")]) as $linked
          | ($files | split("\n") | map(select(length > 0)))[]
          | select(IN($linked[]) | not)
          | "\($skill): \(.) is not linked from SKILL.md (orphan-layer-files)"
        ' "$report_file"
      fi
    fi
  fi
}

# flake_problems <skill>: whether the skill's own flake.nix builds it under
# its folder name, from the `skillName` lib/skill-checks.nix read.
flake_problems() {
  jq -r --arg skill "$1" '
    if has($skill) | not then "\($skill): has no flake.nix (skill-flake)"
    elif .[$skill] == null then "\($skill): flake.nix does not build the skill with mkSkillFlake (skill-flake)"
    elif .[$skill] != $skill then "\($skill): flake.nix builds it as skillName \(.[$skill] | tojson), not the folder name (skill-flake)"
    else empty end
  ' <<<"$skill_flakes"
}

check_skill() {
  local dir=$1 skill=$2 md=$1/SKILL.md frontmatter first out
  local desc_meta desc_style desc_single_line desc_key_line desc_line_num raw_line single_line_json
  if ! [[ $skill =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || [ ${#skill} -gt 64 ]; then
    problems+=("$skill: the folder name is not lowercase words joined by hyphens, at most 64 characters (folder-name)")
  fi
  if [ ! -f "$md" ]; then
    problems+=("$skill: has no SKILL.md (skill-md)")
    return
  fi
  # A `---` line may end in CR, for a SKILL.md with CRLF line endings.
  first=$(head -n 1 "$md")
  if [ "${first%$'\r'}" != --- ] || ! grep -qxE -e $'---\r?' < <(tail -n +2 "$md"); then
    problems+=("$skill: SKILL.md does not open with a frontmatter block between --- lines (frontmatter)")
  elif ! frontmatter=$(yq --front-matter=extract -o=json . "$md" 2>&1); then
    frontmatter=$(tr -s '\n' ' ' <<<"${frontmatter##*SKILL.md\': }")
    problems+=("$skill: frontmatter is not valid YAML: ${frontmatter% } (frontmatter)")
  else
    desc_style=
    desc_single_line=true
    if jq -e 'type == "object" and (.description | type) == "string"' <<<"$frontmatter" >/dev/null; then
      desc_meta=$(yq --front-matter=extract -o=json '{"style": (.description | style), "key_line": (.description | key | line), "line": (.description | line)}' "$md")
      desc_style=$(jq -r '.style // ""' <<<"$desc_meta")
      desc_key_line=$(jq -r '.key_line' <<<"$desc_meta")
      desc_line_num=$(jq -r '.line' <<<"$desc_meta")
      if [ "$desc_key_line" != "$desc_line_num" ]; then
        desc_single_line=false
      else
        raw_line=$(read_line "$md" "$((desc_key_line + 1))")
        if ! single_line_json=$(yq -o=json . <<<"$raw_line" 2>/dev/null) ||
          ! jq -e --argjson full "$frontmatter" 'type == "object" and .description == $full.description' <<<"$single_line_json" >/dev/null; then
          desc_single_line=false
        fi
      fi
    fi
    out=$(frontmatter_problems "$skill" "$desc_style" "$desc_single_line" <<<"$frontmatter")
    add_problems "$out"
  fi
  if [ "$skill_flake" = true ]; then
    out=$(flake_problems "$skill")
    add_problems "$out"
  fi
  if [ "$relative_links" = true ] || [ "$orphan_layer_files" = true ]; then
    out=$(link_problems "$skill" "$dir")
    add_problems "$out"
  fi
}

# A skill folder, for the skills-exist rule, is a folder, not a link to
# one, other than Python's cache, as lib/skill-checks.nix counts them.
checked=0
for dir in "$skills"/*/; do
  dir=${dir%/}
  [ -d "$dir" ] || continue
  check_skill "$dir" "${dir##*/}"
  if [ ! -L "$dir" ] && [ "${dir##*/}" != __pycache__ ]; then
    checked=$((checked + 1))
  fi
done
skills_dir=$(jq -r '."skills-dir"' "$settings")
[ "$checked" -gt 0 ] || problems+=("$skills_dir: holds no skill folder (skills-exist)")

listed_skills=()
[ -z "$trigger_first" ] || mapfile -t listed_skills <<<"$trigger_first"
for listed in "${listed_skills[@]}"; do
  [ -d "$skills/$listed" ] ||
    problems+=("$listed: listed in trigger-first, but there is no such skill (trigger-first)")
done

if [ ${#problems[@]} -gt 0 ]; then
  printf '%s\n' "${problems[@]}"
  exit 1
fi
echo "skill-description: every skill under $skills passes"
