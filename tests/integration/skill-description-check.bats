#!/usr/bin/env bats
# The shared skill-description check on the fixture repositories
# tests/example-skill-checks-good, tests/example-skill-checks-bad and
# tests/example-skill-checks-flake.
# Inputs: SKILL_DESCRIPTION_CHECK — the check's program
#         GOOD_SETTINGS, GOOD_SKILLS — the good fixture's settings file and
#           skills folder, as lib/skill-checks.nix makes them for the check
#         BAD_SETTINGS, BAD_SKILLS — the same for the bad fixture, in which
#           each skill breaks one rule
#         FLAKE_SETTINGS, FLAKE_SKILLS — the same for the flake fixture,
#           whose skills each break the skill-flake rule
#         EMPTY_SETTINGS, EMPTY_SKILLS — the same for
#           tests/example-skill-checks-empty, whose skills folder holds no
#           skill
setup() { source "$BATS_HELPERS"; }

check_bad() { run "$SKILL_DESCRIPTION_CHECK" --settings "${1:-$BAD_SETTINGS}" "$BAD_SKILLS"; }

@test "a repository that keeps every rule passes, a SKILL.md with CRLF line endings among it" {
  run "$SKILL_DESCRIPTION_CHECK" --settings "$GOOD_SETTINGS" "$GOOD_SKILLS"
  assert_success
  assert_output "skill-description: every skill under $GOOD_SKILLS passes"
}

@test "a skill without a SKILL.md fails the check, naming the skill and skill-md" {
  check_bad
  assert_failure 1
  assert_line "no-skill-md: has no SKILL.md (skill-md)"
}

@test "a SKILL.md without a frontmatter block fails the check, naming the skill and frontmatter" {
  check_bad
  assert_failure 1
  assert_line "no-frontmatter: SKILL.md does not open with a frontmatter block between --- lines (frontmatter)"
  assert_line "unclosed-frontmatter: SKILL.md does not open with a frontmatter block between --- lines (frontmatter)"
}

@test "a frontmatter that isn't a YAML mapping fails the check, naming the skill and frontmatter" {
  check_bad
  assert_failure 1
  assert_line --regexp '^invalid-yaml: frontmatter is not valid YAML: (yaml: line 2, column [0-9]+|go-yaml load error in scanner at L2\.C[0-9]+): mapping values are not allowed in this context \(frontmatter\)$'
  assert_line "list-frontmatter: frontmatter is a list, not a mapping (frontmatter)"
  assert_line "empty-frontmatter: frontmatter is empty, not a mapping (frontmatter)"
}

@test "a name other than the folder's fails the check, naming the skill and name" {
  check_bad
  assert_failure 1
  assert_line 'wrong-name: frontmatter name is "another-name", not the folder name (name)'
}

@test "a folder name that isn't lowercase words of at most 64 characters fails the check, naming the skill and folder-name" {
  check_bad
  assert_failure 1
  assert_line "Bad_Folder: the folder name is not lowercase words joined by hyphens, at most 64 characters (folder-name)"
  assert_line "a-folder-name-that-runs-past-the-sixty-four-character-limit-abcde: the folder name is not lowercase words joined by hyphens, at most 64 characters (folder-name)"
}

@test "a missing, empty, non-string or long description fails the check, naming the skill and description" {
  check_bad
  assert_failure 1
  assert_line "no-description: frontmatter has no description (description)"
  assert_line "number-description: description is 42, not a string (description)"
  assert_line "blank-description: description is empty (description)"
  assert_line --regexp '^long-description: description is 1[0-9]{3} characters, over 1024 \(description\)$'
}

@test "a YAML block scalar, embedded newline or multiline description fails the check, naming the skill and description" {
  check_bad
  assert_failure 1
  assert_line "folded-description: description uses a YAML folded block scalar; it must be a single line (description)"
  assert_line "literal-description: description uses a YAML literal block scalar; it must be a single line (description)"
  assert_line "escaped-newline-description: description contains a newline; it must be a single line (description)"
  assert_line "multiline-quoted-description: description spans multiple lines; it must be a single line (description)"
  assert_line "multiline-plain-description: description spans multiple lines; it must be a single line (description)"
}

@test "a trigger-first skill's description that misses the form fails the check, naming the skill and trigger-first" {
  check_bad
  assert_failure 1
  assert_line 'trigger-without-load: description does not open on "Load ", saying when to load the skill (trigger-first)'
  assert_line --regexp '^trigger-too-long: description is 5[0-9]{2} characters, over the trigger-first 500 \(trigger-first\)$'
  assert_line "no-such-skill: listed in trigger-first, but there is no such skill (trigger-first)"
}

@test "a link to a file the skill doesn't hold fails the check, though the skill's lychee settings would ignore it" {
  check_bad
  assert_failure 1
  assert_line "broken-link: SKILL.md links to missing.md, which is not in the skill (relative-links)"
  assert_line "broken-link: SKILL.md links to ../wrong-name/SKILL.md, outside the skill (relative-links)"
}

@test "the bad fixture's problems are the ones above and no others" {
  check_bad
  assert_failure 1
  assert_equal "${#lines[@]}" 23
}

@test "single-line plain and quoted descriptions pass, while other block scalar headers and next-line values fail" {
  local dir=$BATS_TEST_TMPDIR/skills settings=$BATS_TEST_TMPDIR/settings.json
  jq '.description += {"trigger-first": [], "skill-flake": false}' "$GOOD_SETTINGS" >"$settings"

  mkdir -p "$dir/plain-one-line" "$dir/double-quoted" "$dir/single-quoted"
  cat >"$dir/plain-one-line/SKILL.md" <<'EOF'
---
name: plain-one-line
description: A plain single-line description.
---
EOF
  cat >"$dir/double-quoted/SKILL.md" <<'EOF'
---
name: double-quoted
description: "A double-quoted single-line description: with a colon."
---
EOF
  cat >"$dir/single-quoted/SKILL.md" <<'EOF'
---
name: single-quoted
description: 'A single-quoted single-line description with literal \n text.'
---
EOF

  run "$SKILL_DESCRIPTION_CHECK" --settings "$settings" "$dir"
  assert_success

  mkdir -p "$dir/folded-clip" "$dir/folded-keep" "$dir/literal-clip" "$dir/literal-indent" "$dir/next-line-value"
  cat >"$dir/folded-clip/SKILL.md" <<'EOF'
---
name: folded-clip
description: >
  Folded block scalar with default clip chomping.
---
EOF
  cat >"$dir/folded-keep/SKILL.md" <<'EOF'
---
name: folded-keep
description: >+
  Folded block scalar with keep chomping.
---
EOF
  cat >"$dir/literal-clip/SKILL.md" <<'EOF'
---
name: literal-clip
description: |
  Literal block scalar with default clip chomping.
---
EOF
  cat >"$dir/literal-indent/SKILL.md" <<'EOF'
---
name: literal-indent
description: |-2
  Literal block scalar with explicit indentation indicator.
---
EOF
  cat >"$dir/next-line-value/SKILL.md" <<'EOF'
---
name: next-line-value
description:
  A plain description placed on the line after the key.
---
EOF

  run "$SKILL_DESCRIPTION_CHECK" --settings "$settings" "$dir"
  assert_failure 1
  assert_line "folded-clip: description uses a YAML folded block scalar; it must be a single line (description)"
  assert_line "folded-keep: description uses a YAML folded block scalar; it must be a single line (description)"
  assert_line "literal-clip: description uses a YAML literal block scalar; it must be a single line (description)"
  assert_line "literal-indent: description uses a YAML literal block scalar; it must be a single line (description)"
  assert_line "next-line-value: description spans multiple lines; it must be a single line (description)"
  assert_equal "${#lines[@]}" 5
}

@test "the trigger-first prefix is a setting" {
  jq '.description."trigger-first-prefix" = "Use when "' "$BAD_SETTINGS" >"$BATS_TEST_TMPDIR/settings.json"
  check_bad "$BATS_TEST_TMPDIR/settings.json"
  assert_failure 1
  refute_line --partial "trigger-without-load:"
  assert_line 'trigger-too-long: description does not open on "Use when ", saying when to load the skill (trigger-first)'
}

@test "relative-links set off reports no link" {
  jq '.description."relative-links" = false' "$BAD_SETTINGS" >"$BATS_TEST_TMPDIR/settings.json"
  check_bad "$BATS_TEST_TMPDIR/settings.json"
  assert_failure 1
  refute_line --partial "(relative-links)"
}

@test "a skill's own flake.nix that doesn't build it under its folder name fails the check, naming the skill and skill-flake" {
  run "$SKILL_DESCRIPTION_CHECK" --settings "$FLAKE_SETTINGS" "$FLAKE_SKILLS"
  assert_failure 1
  assert_line 'flake-other-name: flake.nix builds it as skillName "another-name", not the folder name (skill-flake)'
  assert_line "flake-missing: has no flake.nix (skill-flake)"
  assert_line "flake-without-mk-skill-flake: flake.nix does not build the skill with mkSkillFlake (skill-flake)"
  assert_equal "${#lines[@]}" 3
}

@test "a skills folder that holds no skill fails the check, naming skills-exist" {
  run "$SKILL_DESCRIPTION_CHECK" --settings "$EMPTY_SETTINGS" "$EMPTY_SKILLS"
  assert_failure 1
  assert_file_exists "$EMPTY_SKILLS/.gitkeep"
  assert_output "skills: holds no skill folder (skills-exist)"
}

@test "a call without a settings file or a skills folder is a usage error" {
  run "$SKILL_DESCRIPTION_CHECK" --settings "$GOOD_SETTINGS"
  assert_failure 2
  assert_output --partial "Usage: skill-description-check"
}

@test "offline link checking still passes when SSL_CERT_FILE points at /no-cert-file.crt" {
  run env SSL_CERT_FILE=/no-cert-file.crt "$SKILL_DESCRIPTION_CHECK" --settings "$GOOD_SETTINGS" "$GOOD_SKILLS"
  assert_success
  assert_output --partial "passes"
}

@test "description word and character budgets fail over defaults and are configurable" {
  local dir=$BATS_TEST_TMPDIR/skills settings=$BATS_TEST_TMPDIR/settings.json
  jq '.description += {"trigger-first": [], "skill-flake": false, "max-words": 20, "max-chars": 150, "terse-trigger-lint": true}' \
    "$GOOD_SETTINGS" >"$settings"

  mkdir -p "$dir/terse-ok" "$dir/too-many-words" "$dir/too-many-chars"
  cat >"$dir/terse-ok/SKILL.md" <<'EOF'
---
name: terse-ok
description: Load when editing Nix skill flakes or packaging scripts.
---
EOF
  cat >"$dir/too-many-words/SKILL.md" <<'EOF'
---
name: too-many-words
description: one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty twentyone
---
EOF
  cat >"$dir/too-many-chars/SKILL.md" <<'EOF'
---
name: too-many-chars
description: Load-when-configuring-supercalifragilisticexpialidocious-monorepos-with-extraordinarily-long-hyphenated-identifiers-exceeding-one-hundred-fifty-characters-total.
---
EOF

  run "$SKILL_DESCRIPTION_CHECK" --settings "$settings" "$dir"
  assert_failure 1
  refute_line --partial "terse-ok:"
  assert_line "too-many-words: description is 21 words, over max-words 20 (description-budget)"
  assert_line --regexp '^too-many-chars: description is 1[5-9][0-9] characters, over max-chars 150 \(description-budget\)$'
  assert_equal "${#lines[@]}" 2

  # Setting max-words and max-chars to 0 disables those budget limits.
  jq '.description += {"max-words": 0, "max-chars": 0}' "$settings" >"$BATS_TEST_TMPDIR/off.json"
  run "$SKILL_DESCRIPTION_CHECK" --settings "$BATS_TEST_TMPDIR/off.json" "$dir"
  assert_success
}

@test "terse-trigger-lint flags Covers inventories and whenever/every always-on phrasing" {
  local dir=$BATS_TEST_TMPDIR/skills settings=$BATS_TEST_TMPDIR/settings.json
  jq '.description += {"trigger-first": [], "skill-flake": false, "max-words": 30, "max-chars": 200, "terse-trigger-lint": true}' \
    "$GOOD_SETTINGS" >"$settings"

  mkdir -p "$dir/covers-inventory" "$dir/whenever-phrasing" "$dir/every-phrasing" "$dir/clean-trigger"
  cat >"$dir/covers-inventory/SKILL.md" <<'EOF'
---
name: covers-inventory
description: Package Nix skills. Covers derivations, hooks, and checks.
---
EOF
  cat >"$dir/whenever-phrasing/SKILL.md" <<'EOF'
---
name: whenever-phrasing
description: Load whenever editing a Nix flake.
---
EOF
  cat >"$dir/every-phrasing/SKILL.md" <<'EOF'
---
name: every-phrasing
description: Load before every commit in a repository.
---
EOF
  cat >"$dir/clean-trigger/SKILL.md" <<'EOF'
---
name: clean-trigger
description: Load when packaging Nix skills or updating flake checks.
---
EOF

  run "$SKILL_DESCRIPTION_CHECK" --settings "$settings" "$dir"
  assert_failure 1
  refute_line --partial "clean-trigger:"
  assert_line 'covers-inventory: description uses a "Covers ..." inventory; keep it terse and trigger-focused (trigger-phrasing)'
  assert_line 'whenever-phrasing: description uses always-on "whenever" phrasing; name a specific trigger instead (trigger-phrasing)'
  assert_line 'every-phrasing: description uses always-on "every" phrasing; name a specific trigger instead (trigger-phrasing)'
  assert_equal "${#lines[@]}" 3

  # Disabling terse-trigger-lint allows them.
  jq '.description."terse-trigger-lint" = false' "$settings" >"$BATS_TEST_TMPDIR/off.json"
  run "$SKILL_DESCRIPTION_CHECK" --settings "$BATS_TEST_TMPDIR/off.json" "$dir"
  assert_success
}

@test "relative links to references/, harness/, and model-tiers/ are checked and orphan layer files fail" {
  local dir=$BATS_TEST_TMPDIR/skills settings=$BATS_TEST_TMPDIR/settings.json
  jq '.description += {"trigger-first": [], "skill-flake": false, "relative-links": true, "orphan-layer-files": true}' \
    "$GOOD_SETTINGS" >"$settings"

  # Positive fixture: all references/, harness/, and model-tiers/ files are linked.
  mkdir -p "$dir/layered-ok/references" "$dir/layered-ok/harness" "$dir/layered-ok/model-tiers"
  cat >"$dir/layered-ok/SKILL.md" <<'EOF'
---
name: layered-ok
description: Load when editing layered skills.
---

See [ref](references/guide.md), [Claude](harness/claude-code.md#notes), and [std](model-tiers/standard.md).
EOF
  printf '# Guide\n' >"$dir/layered-ok/references/guide.md"
  printf '# Claude\n\n## Notes\n' >"$dir/layered-ok/harness/claude-code.md"
  printf '# Standard\n' >"$dir/layered-ok/model-tiers/standard.md"

  run "$SKILL_DESCRIPTION_CHECK" --settings "$settings" "$dir"
  assert_success

  # Negative fixture: broken harness/tier links and orphan harness/tier files
  # (including one mentioned only inside a fenced code block).
  mkdir -p "$dir/layered-bad/harness" "$dir/layered-bad/model-tiers"
  cat >"$dir/layered-bad/SKILL.md" <<'EOF'
---
name: layered-bad
description: Load when testing broken and orphan layer files.
---

See [missing harness](harness/missing.md) and [missing tier](model-tiers/missing.md).

```markdown
[code-only](harness/orphan-harness.md)
```
EOF
  printf '# Orphan harness\n' >"$dir/layered-bad/harness/orphan-harness.md"
  printf '# Orphan tier\n' >"$dir/layered-bad/model-tiers/orphan-tier.md"

  run "$SKILL_DESCRIPTION_CHECK" --settings "$settings" "$dir"
  assert_failure 1
  assert_line "layered-bad: SKILL.md links to harness/missing.md, which is not in the skill (relative-links)"
  assert_line "layered-bad: SKILL.md links to model-tiers/missing.md, which is not in the skill (relative-links)"
  assert_line "layered-bad: harness/orphan-harness.md is not linked from SKILL.md (orphan-layer-files)"
  assert_line "layered-bad: model-tiers/orphan-tier.md is not linked from SKILL.md (orphan-layer-files)"
  assert_equal "${#lines[@]}" 4

  # Disabling orphan-layer-files stops reporting orphans while keeping link checks.
  jq '.description."orphan-layer-files" = false' "$settings" >"$BATS_TEST_TMPDIR/no-orphan.json"
  run "$SKILL_DESCRIPTION_CHECK" --settings "$BATS_TEST_TMPDIR/no-orphan.json" "$dir"
  assert_failure 1
  refute_line --partial "(orphan-layer-files)"
  assert_line "layered-bad: SKILL.md links to harness/missing.md, which is not in the skill (relative-links)"
}
