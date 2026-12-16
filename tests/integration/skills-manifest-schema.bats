#!/usr/bin/env bats
# Inputs: SCHEMA_FILE       — path to schemas/skills.v1.schema.json.
#         REPO_SKILLS_YAML  — path to agent-skills-nix's own .agents/skills.yaml.
#         FIXTURES_DIR      — path to tests/fixtures/skills-manifest-schema/.

setup() {
  source "$BATS_HELPERS"
}

@test "schema uses JSON Schema Draft 2020-12 and omits remote \$id for offline sandboxes" {
  run jq -er '
    ."$schema" == "https://json-schema.org/draft/2020-12/schema"
    and (has("$id") | not)
    and ."x-schema-version" == 1
  ' "$SCHEMA_FILE"
  assert_success
}

@test "schema passes check-jsonschema --check-metaschema offline" {
  run check-jsonschema --check-metaschema "$SCHEMA_FILE"
  assert_success
}

@test "repository .agents/skills.yaml validates against schema" {
  run check-jsonschema --schemafile "$SCHEMA_FILE" "$REPO_SKILLS_YAML"
  assert_success
}

@test "valid single-family fixture passes" {
  run check-jsonschema --schemafile "$SCHEMA_FILE" "$FIXTURES_DIR/valid-single-family.yaml"
  assert_success
}

@test "valid full fixture (rev, family list, extra) passes" {
  run check-jsonschema --schemafile "$SCHEMA_FILE" "$FIXTURES_DIR/valid-full.yaml"
  assert_success
}

@test "valid extra-only fixture passes" {
  run check-jsonschema --schemafile "$SCHEMA_FILE" "$FIXTURES_DIR/valid-extra-only.yaml"
  assert_success
}

@test "malformed fixture with unknown top-level key fails" {
  run check-jsonschema --schemafile "$SCHEMA_FILE" "$FIXTURES_DIR/invalid-unknown-key.yaml"
  assert_failure
}

@test "malformed fixture with empty family string fails" {
  run check-jsonschema --schemafile "$SCHEMA_FILE" "$FIXTURES_DIR/invalid-empty-family.yaml"
  assert_failure
}

@test "malformed fixture with non-list extra fails" {
  run check-jsonschema --schemafile "$SCHEMA_FILE" "$FIXTURES_DIR/invalid-extra-not-list.yaml"
  assert_failure
}

@test "malformed fixture with empty extra item fails" {
  run check-jsonschema --schemafile "$SCHEMA_FILE" "$FIXTURES_DIR/invalid-empty-extra-item.yaml"
  assert_failure
}

@test "malformed fixture with numeric family fails" {
  run check-jsonschema --schemafile "$SCHEMA_FILE" "$FIXTURES_DIR/invalid-family-number.yaml"
  assert_failure
}

@test "retiring catalog key is marked deprecated: true and still validates during 1-cascade window" {
  run jq -er '.properties.catalog.deprecated == true' "$SCHEMA_FILE"
  assert_success

  local manifest="$BATS_TEST_TMPDIR/skills.deprecated.yaml"
  printf 'catalog: github:nhooey/agent-skills-nixpkgs\nfamily: skill-packaging\n' >"$manifest"

  run check-jsonschema --schemafile "$SCHEMA_FILE" "$manifest"
  assert_success
}
