#!/usr/bin/env bats
# Integration tests for all four pure-nixpkgs mechanical skill checks:
# 1. skill-shipped-links-check (passing & failing on packaged derivations)
# 2. skill-budget-check per-SKILL.md line and token ceilings
# 3. skill-scripts-check (passing, skipping with no scripts, failing shell/Python)
# 4. skill-public-leak-check (passing & failing host home paths + forbidden terms)
#
# Inputs:
#   SHIPPED_LINKS_CHECK, BUDGET_CHECK, SCRIPTS_CHECK, PUBLIC_LEAK_CHECK
#   PASSING_PKG, PASSING_SKILLS, NO_SCRIPTS_SKILLS
#   FAILING_LINKS_PKG, FAILING_BUDGET_PKG, FAILING_SCRIPTS_SKILLS, FAILING_LEAK_PKG

setup() { source "$BATS_HELPERS"; }

# ── 1. Shipped-file link integrity ──────────────────────────────────────

@test "shipped-links passes on packaged skill with shipped extraFiles and reference links" {
  run "$SHIPPED_LINKS_CHECK" "$PASSING_PKG"
  assert_success
  assert_output --partial "skill-shipped-links: 1 skill(s) (4 Markdown file(s)) passed"
}

@test "shipped-links catches unshipped loose files, broken reference links, and escaping links" {
  run "$SHIPPED_LINKS_CHECK" "$FAILING_LINKS_PKG"
  assert_failure 1
  assert_line "broken-links-skill: SKILL.md links to unshipped.md, which is not in the shipped skill (shipped-links)"
  assert_line "broken-links-skill: references/guide.md links to references/missing-ref.md, which is not in the shipped skill (shipped-links)"
  assert_line "broken-links-skill: SKILL.md links to ../other-skill/SKILL.md, outside the shipped skill (shipped-links)"
}

@test "shipped-links respects --ignore-pattern escape hatch" {
  run "$SHIPPED_LINKS_CHECK" \
    --ignore-pattern 'unshipped\.md' \
    --ignore-pattern 'missing-ref\.md' \
    --ignore-pattern 'other-skill/SKILL\.md' \
    "$FAILING_LINKS_PKG"
  assert_success
}

# ── 2. SKILL.md token and line budget gate ──────────────────────────────

@test "skill-budget-check passes within per-SKILL.md line and token ceilings" {
  run "$BUDGET_CHECK" --skills-dir "$PASSING_PKG" --max-skill-lines 100 --max-skill-tokens 500 --json
  assert_success
  assert_equal "$(jq -r '.status' <<<"$output")" "PASS"
  assert_equal "$(jq -r '.skill_md_violations | length' <<<"$output")" "0"
  assert_equal "$(jq -r '.max_skill_lines' <<<"$output")" "100"
  assert_equal "$(jq -r '.max_skill_tokens' <<<"$output")" "500"
}

@test "skill-budget-check fails when SKILL.md exceeds max-skill-lines or max-skill-tokens" {
  run "$BUDGET_CHECK" --skills-dir "$FAILING_BUDGET_PKG" --max-skill-lines 15 --max-skill-tokens 200
  assert_failure 1
  assert_line --partial "Skill budget: FAIL"
  assert_line --partial "bloated-skill: SKILL.md has"
  assert_line --partial "over limit 15"
  assert_line --partial "over limit 200"

  run "$BUDGET_CHECK" --skills-dir "$FAILING_BUDGET_PKG" --max-skill-lines 15 --max-skill-tokens 200 --json
  assert_failure 1
  assert_equal "$(jq -r '.status' <<<"$output")" "FAIL"
  assert_equal "$(jq -r '.skill_md_violations | length' <<<"$output")" "2"
}

# ── 3. Shipped-script linting on skills/*/scripts/ ──────────────────────

@test "skill-scripts-check passes on clean shell and Python scripts" {
  run "$SCRIPTS_CHECK" "$PASSING_SKILLS"
  assert_success
  assert_output "skill-scripts: passed (1 shell script(s), 1 Python script(s))"
}

@test "skill-scripts-check skips cleanly when no scripts are shipped" {
  run "$SCRIPTS_CHECK" "$NO_SCRIPTS_SKILLS"
  assert_success
  assert_output "skill-scripts: no shipped shell or Python scripts found; skipping"
}

@test "skill-scripts-check fails on broken shell and Python scripts" {
  run "$SCRIPTS_CHECK" "$FAILING_SCRIPTS_SKILLS"
  assert_failure 1
  assert_output --partial "SC2034"
  assert_output --partial "SC2086"
  assert_output --partial "F401"
  assert_output --partial "F821"
}

# ── 4. Public-leak guard ────────────────────────────────────────────────

@test "public-leak-check passes on clean packaged skill" {
  run "$PUBLIC_LEAK_CHECK" --forbid example-private-repo "$PASSING_PKG"
  assert_success
  assert_output --partial "no leaks found"
}

@test "public-leak-check fails on leaked host home paths and configured private identifiers" {
  run "$PUBLIC_LEAK_CHECK" --forbid example-private-repo "$FAILING_LEAK_PKG"
  assert_failure 1
  assert_output --partial "/Users/alice"
  assert_output --partial "/home/bob"
  assert_output --partial 'C:\Users\carol'
  assert_output --partial "example-private-repo"
  assert_output --partial "(home-path)"
  assert_output --partial "(forbidden-term)"
}
