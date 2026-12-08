# skill-lock-check: verify a Nix flake.lock contains no duplicate skill
# repository nodes (either numeric-suffix node names like
# `coding-agent-skills_2` or multiple nodes resolving to the same skill
# repository `owner/repo`). Exits 0 on pass, 1 when duplicates are found,
# 2 on usage or parse error.
# Needs jq.

usage() {
  cat <<'EOF'
Usage: skill-lock-check [OPTIONS] <flake.lock>

Checks a Nix flake.lock for duplicate skill repository nodes:
  - numeric-suffix skill node names (e.g. coding-agent-skills_2)
  - multiple skill nodes resolving to the same repository (owner/repo)

Options:
  --json      Emit machine-readable JSON report.
  -h, --help  Show this help text and exit.
EOF
}

json_output=false
lock_file=""

while [ $# -gt 0 ]; do
  case $1 in
  --json)
    json_output=true
    shift
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  -*)
    echo "skill-lock-check: unknown option $1" >&2
    usage >&2
    exit 2
    ;;
  *)
    if [ -n "$lock_file" ]; then
      echo "skill-lock-check: unexpected extra argument: $1" >&2
      usage >&2
      exit 2
    fi
    lock_file=$1
    shift
    ;;
  esac
done

if [ -z "$lock_file" ]; then
  echo "skill-lock-check: missing <flake.lock> argument" >&2
  usage >&2
  exit 2
fi

if [ ! -f "$lock_file" ]; then
  echo "skill-lock-check: lock file not found: $lock_file" >&2
  exit 2
fi

if ! report=$(jq --arg lock_file "$lock_file" '
  if (type != "object") or ((.nodes | type) != "object") then
    error("expected a flake.lock JSON object with a .nodes mapping")
  else
    .
  end
  | def is_skill_node($key; $val):
      (($val.inputs // {}) | (has("agent-skills-nix") or has("agent-skill-flake")))
      or (($key | sub("_[0-9]+$"; "") | ascii_downcase)
          | test("(^|-)skills?(-src)?$|skillspkgs|agent-skills-nixpkgs"))
      or ((($val.locked.repo // $val.original.repo // "") | ascii_downcase)
          | test("(^|-)skills?(-src)?$|skillspkgs|agent-skills-nixpkgs"));

    def repo_locator($locked):
      if $locked == null then null
      elif ($locked.owner != null and $locked.repo != null) then
        "\($locked.owner | ascii_downcase)/\($locked.repo | ascii_downcase)"
        + (if ($locked.dir // "") != "" then "?dir=\($locked.dir)" else "" end)
      elif ($locked.url != null) then
        "git:\($locked.url)"
        + (if ($locked.dir // "") != "" then "?dir=\($locked.dir)" else "" end)
      elif ($locked.path != null) then
        "path:\($locked.path)"
        + (if ($locked.dir // "") != "" then "?dir=\($locked.dir)" else "" end)
      else
        null
      end;

    (.nodes
      | to_entries
      | map(select(.key != "root" and .value.locked != null and is_skill_node(.key; .value)))
      | map({
          node: .key,
          repo: repo_locator(.value.locked),
          has_numeric_suffix: (.key | test("_[0-9]+$")),
          rev: (.value.locked.rev // null)
        })
      | sort_by(.node)
    ) as $skill_nodes
    | ($skill_nodes | map(select(.has_numeric_suffix))) as $numeric_suffix_nodes
    | ($skill_nodes
        | map(select(.repo != null))
        | group_by(.repo)
        | map(select(length > 1) | {
            repo: .[0].repo,
            nodes: (map(.node) | sort)
          })
        | sort_by(.repo)
      ) as $duplicate_repos
    | {
        status: (if (($numeric_suffix_nodes | length) > 0 or ($duplicate_repos | length) > 0) then "FAIL" else "PASS" end),
        lock_file: $lock_file,
        skill_node_count: ($skill_nodes | length),
        numeric_suffix_nodes: $numeric_suffix_nodes,
        duplicate_repos: $duplicate_repos
      }
' "$lock_file" 2>&1); then
  echo "skill-lock-check: failed to parse $lock_file: $report" >&2
  exit 2
fi

if [ "$json_output" = true ]; then
  jq '.' <<<"$report"
else
  jq --raw-output '
    if .status == "PASS" then
      "Skill lock check: PASS (\(.skill_node_count) skill repository nodes, no duplicates)"
    else
      "Skill lock check: FAIL (duplicate skill repository nodes in \(.lock_file))",
      (if (.numeric_suffix_nodes | length) > 0 then
        "",
        "Numeric-suffix skill nodes:",
        (.numeric_suffix_nodes[] | "  \(.node) -> \(.repo // "unknown")")
      else empty end),
      (if (.duplicate_repos | length) > 0 then
        "",
        "Duplicate skill repositories:",
        (.duplicate_repos[] | "  \(.repo): \(.nodes | join(", "))")
      else empty end),
      "",
      "Fix: route skill inputs through one root agent-skills-nixpkgs input with follows, then re-lock."
    end
  ' <<<"$report"
fi

status=$(jq --raw-output '.status' <<<"$report")
if [ "$status" = "FAIL" ]; then
  exit 1
fi
