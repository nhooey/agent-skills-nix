#!/usr/bin/env bats
# Unit tests for `skill-budget-check`: startup token estimation across skills,
# workspace rule files, and MCP schema reserve, sorted reporting, pass/fail
# exit codes, and real YAML frontmatter parsing.
# Inputs: SKILL_BUDGET_CHECK — path to the `skill-budget-check` executable.
#         ALL_SKILLS_ENV     — Nix store path of an aggregate skills env.
setup() { source "$BATS_HELPERS"; }

make_skill() {
  local root=$1 name=$2 desc=$3
  mkdir -p "$root/$name"
  cat >"$root/$name/SKILL.md" <<EOF
---
name: $name
description: $desc
---

# $name
EOF
}

@test "passes within ceiling and reports per-category and per-skill totals sorted by largest" {
  local skills=$BATS_TEST_TMPDIR/skills ws=$BATS_TEST_TMPDIR/ws
  mkdir -p "$skills" "$ws/.agents/rules"
  make_skill "$skills" small "Short trigger."
  make_skill "$skills" large "Load when editing large Nix flakes with multiple outputs and custom builders."
  printf 'Workspace rules for AGENTS.\n' >"$ws/AGENTS.md"
  printf 'Claude rule.\n' >"$ws/CLAUDE.md"
  printf 'Extra rule under .agents/rules.\n' >"$ws/.agents/rules/style.md"

  run "$SKILL_BUDGET_CHECK" --skills-dir "$skills" --workspace-dir "$ws"
  assert_success
  assert_line --partial "Startup token budget: PASS"
  assert_line --partial "8000 MCP reserve"
  assert_line --partial "Categories (by tokens):"
  assert_line --partial "Skills (by tokens):"
  assert_line --partial "Rules (by tokens):"

  # Verify JSON structure and descending sort order.
  run "$SKILL_BUDGET_CHECK" --skills-dir "$skills" --workspace-dir "$ws" --json
  assert_success
  assert_equal "$(jq -r '.status' <<<"$output")" "PASS"
  assert_equal "$(jq -r '.budget' <<<"$output")" "20000"
  assert_equal "$(jq -r '.mcp_reserve' <<<"$output")" "8000"
  assert_equal "$(jq -r '.ceiling' <<<"$output")" "12000"
  assert_equal "$(jq -r '.max_skill_lines' <<<"$output")" "500"
  assert_equal "$(jq -r '.max_skill_tokens' <<<"$output")" "5000"
  assert_equal "$(jq -r '.skills[0].name' <<<"$output")" "large"
  assert_equal "$(jq -r '.skills[1].name' <<<"$output")" "small"
  assert_equal "$(jq -r '.categories[0].name' <<<"$output")" "mcp-reserve"
  assert_equal "$(jq -r '.rules | length' <<<"$output")" "3"
}

@test "fails with exit 1 when skills plus rules exceed ceiling" {
  local skills=$BATS_TEST_TMPDIR/skills ws=$BATS_TEST_TMPDIR/ws
  mkdir -p "$skills" "$ws"
  make_skill "$skills" alpha "Load when authoring Nix flake libraries and module definitions."
  make_skill "$skills" beta "Load when debugging shell scripts and bats test suites."
  printf 'Workspace instructions that consume additional startup tokens.\n' >"$ws/AGENTS.md"

  run "$SKILL_BUDGET_CHECK" --skills-dir "$skills" --workspace-dir "$ws" --budget 100 --mcp-reserve 80
  assert_failure 1
  assert_line --partial "Startup token budget: FAIL"
  assert_line --partial "over ceiling by"
}

@test "explicit --ceiling overrides budget minus mcp-reserve" {
  local skills=$BATS_TEST_TMPDIR/skills
  mkdir -p "$skills"
  make_skill "$skills" alpha "Short trigger."

  run "$SKILL_BUDGET_CHECK" --skills-dir "$skills" --ceiling 2
  assert_failure 1
  assert_line --partial "Startup token budget: FAIL"
}

@test "parses quoted YAML frontmatter with colons and fails with exit 2 on invalid YAML" {
  local skills=$BATS_TEST_TMPDIR/skills bad=$BATS_TEST_TMPDIR/bad
  mkdir -p "$skills/quoted" "$bad/broken"
  cat >"$skills/quoted/SKILL.md" <<'EOF'
---
name: quoted
description: "Load when editing YAML: handles colons and # hashes cleanly."
---
EOF
  run "$SKILL_BUDGET_CHECK" --skills-dir "$skills" --json
  assert_success
  assert_equal "$(jq -r '.skills[0].name' <<<"$output")" "quoted"

  cat >"$bad/broken/SKILL.md" <<'EOF'
---
name: broken
description: unquoted: invalid: yaml
---
EOF
  run "$SKILL_BUDGET_CHECK" --skills-dir "$bad"
  assert_failure 2
  assert_output --partial "failed to parse YAML frontmatter"
}

@test "reads installed skills directly from a Nix skills env store path" {
  run "$SKILL_BUDGET_CHECK" --skills-dir "$ALL_SKILLS_ENV" --json
  assert_success
  assert_equal "$(jq -r '.status' <<<"$output")" "PASS"
  assert_equal "$(jq -r '.skills | length' <<<"$output")" "2"
}

@test "enforces calibrated default per-SKILL.md limits and allows 0 opt-out" {
  local skills=$BATS_TEST_TMPDIR/oversized
  mkdir -p "$skills/too-many-lines" "$skills/too-many-tokens"

  {
    printf '%s\n' '---' 'name: too-many-lines' 'description: Short trigger.' '---' '' '# Lines'
    seq -f 'Line %04g.' 1 510
  } >"$skills/too-many-lines/SKILL.md"

  {
    printf '%s\n' '---' 'name: too-many-tokens' 'description: Short trigger.' '---' '' '# Tokens'
    for _ in $(seq 1 120); do
      printf 'word-token-padding-sequence-for-default-per-skill-budget-limit-check %.0s' {1..3}
      printf '\n'
    done
  } >"$skills/too-many-tokens/SKILL.md"

  run "$SKILL_BUDGET_CHECK" --skills-dir "$skills" --json
  assert_failure 1
  assert_equal "$(jq -r '.status' <<<"$output")" "FAIL"
  assert_equal "$(jq -r '.max_skill_lines' <<<"$output")" "500"
  assert_equal "$(jq -r '.max_skill_tokens' <<<"$output")" "5000"
  assert_equal "$(jq -r '.skill_md_violations | map("\(.skill):\(.metric)") | sort | join(",")' <<<"$output")" \
    "too-many-lines:lines,too-many-tokens:tokens"

  # Explicit 0 opts out of both per-SKILL.md limits cleanly.
  run "$SKILL_BUDGET_CHECK" --skills-dir "$skills" --max-skill-lines 0 --max-skill-tokens 0 --json
  assert_success
  assert_equal "$(jq -r '.status' <<<"$output")" "PASS"
  assert_equal "$(jq -r '.max_skill_lines' <<<"$output")" "0"
  assert_equal "$(jq -r '.max_skill_tokens' <<<"$output")" "0"
  assert_equal "$(jq -r '.skill_md_violations | length' <<<"$output")" "0"
}
