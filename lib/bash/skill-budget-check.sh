# skill-budget-check: estimate startup customization tokens for installed
# skills (SKILL.md name + description frontmatter), optional workspace rule
# files (AGENTS.md, CLAUDE.md, .agents/rules/), and an eager MCP schema
# reserve. Exits 0 within ceiling, 1 when over ceiling, 2 on usage/parse error.
# Needs coreutils, findutils, jq, and yq-go.

usage() {
  cat <<'EOF'
Usage: skill-budget-check [OPTIONS] [SKILLS_DIR...]

Estimates startup customization tokens for skills, optional workspace rule
files, and a configurable reserve for eager MCP tool schemas.

Options:
  --skills-dir <dir>       Directory holding skills (<dir>/*/SKILL.md,
                           <dir>/share/agent-skills/*/SKILL.md, or a single
                           skill dir with <dir>/SKILL.md). Repeatable.
  --workspace-dir <dir>    Workspace root to inspect for AGENTS.md, CLAUDE.md,
                           and files under .agents/rules/.
  --rules-file <file>      Additional rule file to count. Repeatable.
  --budget <tokens>        Total startup token budget (default: 20000).
  --mcp-reserve <tokens>   Tokens reserved for eager MCP schemas (default: 8000).
  --ceiling <tokens>       Explicit ceiling for skills + rules
                           (default: budget - mcp-reserve).
  --bytes-per-token <n>    Deterministic UTF-8 bytes per token divisor (default: 4).
  --json                   Emit machine-readable JSON report.
  --help                   Show this help text and exit.
EOF
}

is_non_negative_int() {
  [[ $1 =~ ^[0-9]+$ ]]
}

is_positive_int() {
  [[ $1 =~ ^[1-9][0-9]*$ ]]
}

skills_dirs=()
workspace_dir=""
rules_files=()
budget=20000
mcp_reserve=8000
ceiling=""
bytes_per_token=4
json_output=false

while [ $# -gt 0 ]; do
  case $1 in
  --skills-dir)
    [ $# -ge 2 ] || {
      echo "skill-budget-check: --skills-dir requires an argument" >&2
      exit 2
    }
    skills_dirs+=("$2")
    shift 2
    ;;
  --workspace-dir)
    [ $# -ge 2 ] || {
      echo "skill-budget-check: --workspace-dir requires an argument" >&2
      exit 2
    }
    workspace_dir=$2
    shift 2
    ;;
  --rules-file)
    [ $# -ge 2 ] || {
      echo "skill-budget-check: --rules-file requires an argument" >&2
      exit 2
    }
    rules_files+=("$2")
    shift 2
    ;;
  --budget)
    [ $# -ge 2 ] || {
      echo "skill-budget-check: --budget requires an argument" >&2
      exit 2
    }
    budget=$2
    shift 2
    ;;
  --mcp-reserve)
    [ $# -ge 2 ] || {
      echo "skill-budget-check: --mcp-reserve requires an argument" >&2
      exit 2
    }
    mcp_reserve=$2
    shift 2
    ;;
  --ceiling)
    [ $# -ge 2 ] || {
      echo "skill-budget-check: --ceiling requires an argument" >&2
      exit 2
    }
    ceiling=$2
    shift 2
    ;;
  --bytes-per-token)
    [ $# -ge 2 ] || {
      echo "skill-budget-check: --bytes-per-token requires an argument" >&2
      exit 2
    }
    bytes_per_token=$2
    shift 2
    ;;
  --json)
    json_output=true
    shift
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  -*)
    echo "skill-budget-check: unknown option $1" >&2
    usage >&2
    exit 2
    ;;
  *)
    skills_dirs+=("$1")
    shift
    ;;
  esac
done

if ! is_non_negative_int "$budget"; then
  echo "skill-budget-check: --budget must be a non-negative integer, got: $budget" >&2
  exit 2
fi
if ! is_non_negative_int "$mcp_reserve"; then
  echo "skill-budget-check: --mcp-reserve must be a non-negative integer, got: $mcp_reserve" >&2
  exit 2
fi
if [ -n "$ceiling" ] && ! is_non_negative_int "$ceiling"; then
  echo "skill-budget-check: --ceiling must be a non-negative integer, got: $ceiling" >&2
  exit 2
fi
if ! is_positive_int "$bytes_per_token"; then
  echo "skill-budget-check: --bytes-per-token must be a positive integer, got: $bytes_per_token" >&2
  exit 2
fi

if [ ${#skills_dirs[@]} -eq 0 ] && [ -z "$workspace_dir" ] && [ ${#rules_files[@]} -eq 0 ]; then
  echo "skill-budget-check: pass at least one --skills-dir, --workspace-dir, or --rules-file" >&2
  usage >&2
  exit 2
fi

if [ -z "$ceiling" ]; then
  if [ "$budget" -ge "$mcp_reserve" ]; then
    ceiling=$((budget - mcp_reserve))
  else
    ceiling=0
  fi
fi

# Discover SKILL.md files from all --skills-dir inputs.
skill_md_files=()
for raw_dir in "${skills_dirs[@]}"; do
  dir=${raw_dir%/}
  if [ ! -d "$dir" ]; then
    echo "skill-budget-check: skills directory not found: $raw_dir" >&2
    exit 2
  fi
  if [ -f "$dir/SKILL.md" ]; then
    skill_md_files+=("$dir/SKILL.md")
    continue
  fi
  scan_root=$dir
  if [ -d "$dir/share/agent-skills" ]; then
    scan_root="$dir/share/agent-skills"
  fi
  shopt -s nullglob
  for entry in "$scan_root"/*; do
    [ -d "$entry" ] || continue
    [ -f "$entry/SKILL.md" ] || continue
    skill_md_files+=("$entry/SKILL.md")
  done
  shopt -u nullglob
done

# Collect workspace rule files.
# Each item is "<label>\t<path>".
collected_rules=()
if [ -n "$workspace_dir" ]; then
  ws=${workspace_dir%/}
  if [ ! -d "$ws" ]; then
    echo "skill-budget-check: workspace directory not found: $workspace_dir" >&2
    exit 2
  fi
  for candidate in AGENTS.md CLAUDE.md; do
    if [ -f "$ws/$candidate" ]; then
      collected_rules+=("$candidate"$'\t'"$ws/$candidate")
    fi
  done
  if [ -d "$ws/.agents/rules" ]; then
    while IFS= read -r -d '' rule_path; do
      rel_path=${rule_path#"$ws"/}
      collected_rules+=("$rel_path"$'\t'"$rule_path")
    done < <(find -L "$ws/.agents/rules" -type f -print0 | LC_ALL=C sort --zero-terminated)
  fi
fi

for rf in "${rules_files[@]}"; do
  if [ ! -f "$rf" ]; then
    echo "skill-budget-check: rules file not found: $rf" >&2
    exit 2
  fi
  collected_rules+=("$rf"$'\t'"$rf")
done

# Parse each SKILL.md frontmatter via yq-go (a real YAML parser) into NDJSON.
skills_ndjson=""
for md in "${skill_md_files[@]}"; do
  skill_folder=$(basename "$(dirname "$md")")
  if ! fm=$(yq --front-matter=extract --output-format=json . "$md" 2>&1); then
    echo "skill-budget-check: failed to parse YAML frontmatter in $md: $fm" >&2
    exit 2
  fi
  if ! entry=$(jq --compact-output \
    --arg folder "$skill_folder" \
    --arg path "$md" \
    --argjson div "$bytes_per_token" '
    if type != "object" then
      error("frontmatter is not a YAML mapping")
    elif (.description | type) != "string" then
      error("frontmatter description is missing or not a string")
    else
      ((if (.name | type) == "string" and (.name | length) > 0 then .name else $folder end)) as $name
      | ("\($name): \(.description)" | utf8bytelength) as $bytes
      | {
          name: $name,
          path: $path,
          bytes: $bytes,
          tokens: ((($bytes + $div - 1) / $div) | floor)
        }
    end
  ' <<<"$fm" 2>&1); then
    echo "skill-budget-check: invalid frontmatter in $md: $entry" >&2
    exit 2
  fi
  skills_ndjson+="$entry"$'\n'
done

# Measure each rule file's UTF-8 bytes into NDJSON.
rules_ndjson=""
for item in "${collected_rules[@]}"; do
  label=${item%%$'\t'*}
  rpath=${item#*$'\t'}
  rbytes=$(wc --bytes <"$rpath" | tr --delete '[:space:]')
  entry=$(jq --null-input --compact-output \
    --arg label "$label" \
    --arg path "$rpath" \
    --argjson bytes "$rbytes" \
    --argjson div "$bytes_per_token" '{
      name: $label,
      path: $path,
      bytes: $bytes,
      tokens: ((($bytes + $div - 1) / $div) | floor)
    }')
  rules_ndjson+="$entry"$'\n'
done

skills_json=$(jq --slurp '.' <<<"$skills_ndjson")
rules_json=$(jq --slurp '.' <<<"$rules_ndjson")

report=$(jq --null-input \
  --argjson budget "$budget" \
  --argjson mcp_reserve "$mcp_reserve" \
  --argjson ceiling "$ceiling" \
  --argjson bytes_per_token "$bytes_per_token" \
  --argjson skills "$skills_json" \
  --argjson rules "$rules_json" '
  ($skills | sort_by(-.tokens, .name)) as $sorted_skills
  | ($rules | sort_by(-.tokens, .name)) as $sorted_rules
  | ($sorted_skills | map(.tokens) | add // 0) as $skills_tokens
  | ($sorted_rules | map(.tokens) | add // 0) as $rules_tokens
  | ($skills_tokens + $rules_tokens) as $used_tokens
  | ($used_tokens + $mcp_reserve) as $total_with_mcp
  | (if $used_tokens > $ceiling then $used_tokens - $ceiling else 0 end) as $over_by
  | ([
      { name: "skills", tokens: $skills_tokens, count: ($sorted_skills | length) },
      { name: "rules", tokens: $rules_tokens, count: ($sorted_rules | length) },
      { name: "mcp-reserve", tokens: $mcp_reserve, count: null }
    ] | sort_by(-.tokens, .name)) as $categories
  | {
      status: (if $over_by > 0 then "FAIL" else "PASS" end),
      budget: $budget,
      mcp_reserve: $mcp_reserve,
      ceiling: $ceiling,
      bytes_per_token: $bytes_per_token,
      skills_tokens: $skills_tokens,
      rules_tokens: $rules_tokens,
      used_tokens: $used_tokens,
      total_with_mcp: $total_with_mcp,
      over_by: $over_by,
      categories: $categories,
      skills: $sorted_skills,
      rules: $sorted_rules
    }
')

if [ "$json_output" = true ]; then
  jq '.' <<<"$report"
else
  jq --raw-output '
    (if .status == "PASS" then
      "Startup token budget: PASS (\(.used_tokens) / \(.ceiling) tokens; total \(.total_with_mcp) / \(.budget) with \(.mcp_reserve) MCP reserve; \(.bytes_per_token) bytes/token)"
    else
      "Startup token budget: FAIL (\(.used_tokens) / \(.ceiling) tokens, over ceiling by \(.over_by); total \(.total_with_mcp) / \(.budget) with \(.mcp_reserve) MCP reserve; \(.bytes_per_token) bytes/token)"
    end),
    "",
    "Categories (by tokens):",
    (.categories[] |
      if .name == "mcp-reserve" then
        "  \(.tokens)  \(.name) (reserved)"
      elif .name == "skills" then
        "  \(.tokens)  \(.name) (\(.count) skills)"
      else
        "  \(.tokens)  \(.name) (\(.count) files)"
      end
    ),
    (if (.skills | length) > 0 then
      "",
      "Skills (by tokens):",
      (.skills[] | "  \(.tokens)  \(.name) (\(.bytes) bytes)")
    else empty end),
    (if (.rules | length) > 0 then
      "",
      "Rules (by tokens):",
      (.rules[] | "  \(.tokens)  \(.name) (\(.bytes) bytes)")
    else empty end)
  ' <<<"$report"
fi

status=$(jq --raw-output '.status' <<<"$report")
if [ "$status" = "FAIL" ]; then
  exit 1
fi
