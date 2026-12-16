#!/usr/bin/env bats
# Verifies that mkSkill copies optional `harness/` and `model-tiers/` directories
# preserving relative paths from SKILL.md, leaves them absent when the source
# lacks them, and keeps SKILL.md frontmatter `description` independent of Nix
# `meta.description`.
# Inputs: LAYERED_ROOT — example-skill-layered under share/agent-skills.
#         PLAIN_ROOT   — example-skill (no harness/ or model-tiers/) under share/agent-skills.
setup() { source "$BATS_HELPERS"; }

@test "harness/ and model-tiers/ are copied preserving relative paths from SKILL.md" {
  assert [ -f "$LAYERED_ROOT/SKILL.md" ]
  assert [ -f "$LAYERED_ROOT/references/note.md" ]
  assert [ -f "$LAYERED_ROOT/scripts/run.sh" ]
  assert [ -f "$LAYERED_ROOT/harness/claude-code.md" ]
  assert [ -f "$LAYERED_ROOT/model-tiers/standard.md" ]
}

@test "SKILL.md frontmatter description stays terse and independent of Nix meta.description" {
  local desc
  desc=$(yq --front-matter=extract --output-format=json '.description' "$LAYERED_ROOT/SKILL.md" | jq --raw-output '.')
  assert_equal "$desc" "Load when packaging layered skills with harness and tier files."
}

@test "harness/ and model-tiers/ stay optional and absent when source omits them" {
  assert [ -f "$PLAIN_ROOT/SKILL.md" ]
  refute [ -e "$PLAIN_ROOT/harness" ]
  refute [ -e "$PLAIN_ROOT/model-tiers" ]
}
