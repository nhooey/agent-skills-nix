#!/usr/bin/env bats
# Inputs: RECONCILE_VERBATIM_APP — aggregate "exclude-single": a source exposing
#                                  alpha + beta with `beta` excluded.
#         RECONCILE_PREFIXED_APP — same, prefix "px", `exclude = [ "beta" ]`, so
#                                  `px-alpha` lands and `px-beta` never exists.
#         RECONCILE_OVERLAP_APP  — `skills = [ "alpha" "beta" ]` and
#                                  `exclude = [ "beta" ]`; exclude wins.
#         RECONCILE_COMBO_APP    — combination with top-level
#                                  `exclude = [ "beta" "cx-gamma" ]`.
setup() {
  source "$BATS_HELPERS"
  setup_isolated_env
  mkdir -p "$CUSTOM_TARGET"
}

@test "per-source verbatim exclude omits the excluded skill" {
  run "$RECONCILE_VERBATIM_APP" "${scope_args[@]}"
  assert_success

  assert [ -L "$CUSTOM_TARGET/alpha" ]
  assert [ -f "$CUSTOM_TARGET/alpha/SKILL.md" ]
  refute [ -e "$CUSTOM_TARGET/beta" ]
  refute [ -e "$(gc_record beta)" ]
}

@test "per-source prefixed exclude omits the excluded skill" {
  run "$RECONCILE_PREFIXED_APP" "${scope_args[@]}"
  assert_success

  assert [ -L "$CUSTOM_TARGET/px-alpha" ]
  assert [ -f "$CUSTOM_TARGET/px-alpha/SKILL.md" ]
  refute [ -e "$CUSTOM_TARGET/px-beta" ]
  refute [ -e "$CUSTOM_TARGET/alpha" ]
  refute [ -e "$CUSTOM_TARGET/beta" ]
}

@test "overlapping allowlist and exclude omits the excluded skill" {
  run "$RECONCILE_OVERLAP_APP" "${scope_args[@]}"
  assert_success

  assert [ -L "$CUSTOM_TARGET/alpha" ]
  assert [ -f "$CUSTOM_TARGET/alpha/SKILL.md" ]
  refute [ -e "$CUSTOM_TARGET/beta" ]
}

@test "combination top-level exclude omits excluded skills across sources" {
  run "$RECONCILE_COMBO_APP" "${scope_args[@]}"
  assert_success

  assert [ -L "$CUSTOM_TARGET/alpha" ]
  assert [ -f "$CUSTOM_TARGET/alpha/SKILL.md" ]
  refute [ -e "$CUSTOM_TARGET/beta" ]
  refute [ -e "$CUSTOM_TARGET/cx-gamma" ]
}
