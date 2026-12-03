#!/usr/bin/env bats
# Inputs:
#   FORMER_INSTALL_APP   — install alpha+beta built with managedBy = github:nhooey/agent-skill-flake
#   FORMER_ALPHA_PKG     — alpha store path built with managedBy = github:nhooey/agent-skill-flake
#   NEW_RECONCILE_APP    — reconcile alpha+beta built with upstreamUrl = github:nhooey/agent-skills-nix
#                          and formerUpstreamUrls = [ "github:nhooey/agent-skill-flake" ]
#   NEW_PURGE_APP        — purge built with the same new provenance
#   NEW_UNINSTALL_APP    — uninstall built with the same new provenance
#   OTHER_GAMMA_PKG      — gamma store path built by a fork with upstreamUrl = github:someone-else/other-flake
#   OTHER_PURGE_APP      — purge built by that fork (formerUpstreamUrls defaults to [])
#   OTHER_UNINSTALL_APP  — uninstall built by that fork (formerUpstreamUrls defaults to [])
#
# Verifies that ownership checks recognize both the current upstreamUrl and
# formerUpstreamUrls, leave a third lineage alone, and keep a fork's
# default formerUpstreamUrls empty.
setup() {
  source "$BATS_HELPERS"
  setup_isolated_env
  mkdir --parents "$CUSTOM_TARGET"
}

@test "reconcile replaces former-URL skills with new sentinel, sweeps former-URL stray, and spares a third lineage" {
  run "$FORMER_INSTALL_APP" "${scope_args[@]}"
  assert_success
  assert_equal \
    "$(jq --raw-output '.managedBy' "$CUSTOM_TARGET/alpha/.agent-skill-flake-managed.json")" \
    "github:nhooey/agent-skill-flake"
  assert_equal \
    "$(jq --raw-output '.managedBy' "$CUSTOM_TARGET/beta/.agent-skill-flake-managed.json")" \
    "github:nhooey/agent-skill-flake"

  # Stray installed under the former URL (no lock entry) — must be swept.
  ln --symbolic --force --no-dereference \
    "$FORMER_ALPHA_PKG/share/claude-skills/alpha" "$CUSTOM_TARGET/former-stray"

  # Entry installed under a third unrelated lineage — must be left alone.
  ln --symbolic --force --no-dereference \
    "$OTHER_GAMMA_PKG/share/claude-skills/gamma" "$CUSTOM_TARGET/other-skill"

  run "$NEW_RECONCILE_APP" "${scope_args[@]}"
  assert_success
  assert_output --partial "reconciled (install): $CUSTOM_TARGET/alpha ->"
  assert_output --partial "reconciled (install): $CUSTOM_TARGET/beta ->"
  assert_output --partial "reconciled (sweep): $CUSTOM_TARGET/former-stray"
  refute_output --partial "not managed by"

  assert_equal \
    "$(jq --raw-output '.managedBy' "$CUSTOM_TARGET/alpha/.agent-skill-flake-managed.json")" \
    "github:nhooey/agent-skills-nix"
  assert_equal \
    "$(jq --raw-output '.managedBy' "$CUSTOM_TARGET/beta/.agent-skill-flake-managed.json")" \
    "github:nhooey/agent-skills-nix"

  local lock="$CUSTOM_TARGET/.agent-skill-flake-lock.json"
  assert_equal "$(jq --raw-output '.skills.alpha.managedBy' "$lock")" "github:nhooey/agent-skills-nix"
  assert_equal "$(jq --raw-output '.skills.beta.managedBy' "$lock")" "github:nhooey/agent-skills-nix"

  refute [ -L "$CUSTOM_TARGET/former-stray" ]
  assert [ -L "$CUSTOM_TARGET/other-skill" ]
  assert_equal \
    "$(jq --raw-output '.managedBy' "$CUSTOM_TARGET/other-skill/.agent-skill-flake-managed.json")" \
    "github:someone-else/other-flake"
}

@test "purge --yes removes former-URL skills, prints current managedBy, and spares a third lineage" {
  run "$FORMER_INSTALL_APP" "${scope_args[@]}"
  assert_success

  ln --symbolic --force --no-dereference \
    "$OTHER_GAMMA_PKG/share/claude-skills/gamma" "$CUSTOM_TARGET/other-skill"

  run "$NEW_PURGE_APP" "${scope_args[@]}" --yes
  assert_success
  assert_output --partial "purged: $CUSTOM_TARGET/alpha"
  assert_output --partial "purged: $CUSTOM_TARGET/beta"
  assert_output --partial "(managedBy=github:nhooey/agent-skills-nix)"

  refute [ -L "$CUSTOM_TARGET/alpha" ]
  refute [ -L "$CUSTOM_TARGET/beta" ]
  assert [ -L "$CUSTOM_TARGET/other-skill" ]
}

@test "uninstall removes a former-URL skill without refusal and refuses a third lineage" {
  run "$FORMER_INSTALL_APP" "${scope_args[@]}"
  assert_success

  ln --symbolic --force --no-dereference \
    "$OTHER_GAMMA_PKG/share/claude-skills/gamma" "$CUSTOM_TARGET/other-skill"

  run "$NEW_UNINSTALL_APP" "${scope_args[@]}" alpha
  assert_success
  assert_output --partial "uninstalled: alpha"
  refute_output --partial "not managed by"
  refute [ -L "$CUSTOM_TARGET/alpha" ]
  assert [ -L "$CUSTOM_TARGET/beta" ]

  run "$NEW_UNINSTALL_APP" "${scope_args[@]}" other-skill
  assert_failure
  assert_output --partial "skipped: other-skill is not managed by github:nhooey/agent-skills-nix"
  assert [ -L "$CUSTOM_TARGET/other-skill" ]
}

@test "a fork overriding upstreamUrl gets empty formerUpstreamUrls and does not claim former-URL skills" {
  run "$FORMER_INSTALL_APP" "${scope_args[@]}"
  assert_success

  run "$OTHER_PURGE_APP" "${scope_args[@]}" --yes
  assert_success
  assert_output --partial "0 entr(y/ies) purged (managedBy=github:someone-else/other-flake)"
  assert [ -L "$CUSTOM_TARGET/alpha" ]
  assert [ -L "$CUSTOM_TARGET/beta" ]

  run "$OTHER_UNINSTALL_APP" "${scope_args[@]}" alpha
  assert_failure
  assert_output --partial "skipped: alpha is not managed by github:someone-else/other-flake"
  assert [ -L "$CUSTOM_TARGET/alpha" ]
}
