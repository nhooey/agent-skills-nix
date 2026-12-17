#!/usr/bin/env bats
# Integration tests for `lib.mkSkillRepoFlake` apps, pure-nixpkgs formatter,
# and devShell onboarding hint.
#
# Inputs:
#   PREVIEW_BIN, INSTALL_BIN, FORMATTER_BIN
#   PASSING_REPO_ROOT, DEVSHELL_HOOK

setup() { source "$BATS_HELPERS"; }

@test "preview app lists packaged skills, descriptions, and shipped files" {
  run "$PREVIEW_BIN"
  assert_success
  assert_line --partial "Skill bundle: agent-skills-acme-passing-all"
  assert_line --partial "good-skill"
  assert_line --partial "Load when testing passing mechanical checks on a packaged skill."
  assert_line --partial "SKILL.md"
  assert_line --partial "companion.md"
  assert_line --partial "references/guide.md"
  assert_line --partial "1 packaged skill(s)."
}

@test "install app exposes standard scope CLI help" {
  run "$INSTALL_BIN" --help
  assert_success
  assert_output --partial "--scope=personal"
  assert_output --partial "--scope=project"
}

@test "pure-nixpkgs formatter passes on formatted repo and fails on unformatted nix file" {
  run "$FORMATTER_BIN" --check "$PASSING_REPO_ROOT"
  assert_success

  local bad_dir="$BATS_TEST_TMPDIR/unformatted"
  mkdir -p "$bad_dir"
  printf '{   a=1;b   =   2;}\n' >"$bad_dir/bad.nix"

  run "$FORMATTER_BIN" --check "$bad_dir"
  assert_failure 1

  run "$FORMATTER_BIN" "$bad_dir"
  assert_success

  run "$FORMATTER_BIN" --check "$bad_dir"
  assert_success
}

@test "devShell default hook includes non-fatal non-HM onboarding hint" {
  local ws="$BATS_TEST_TMPDIR/ws"
  mkdir -p "$ws/.agents" "$BATS_TEST_TMPDIR/empty-xdg"
  printf 'family: applications\n' >"$ws/.agents/skills.yaml"

  run env XDG_DATA_HOME="$BATS_TEST_TMPDIR/empty-xdg" bash -c "cd '$ws' && eval \"\$DEVSHELL_HOOK\""
  assert_success
  assert_output --partial "nix run github:nhooey/agent-skills-nix#reconcile"
}
