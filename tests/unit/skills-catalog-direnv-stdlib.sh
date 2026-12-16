#!/usr/bin/env bash
# End-to-end check for the evaluated Home Manager `programs.direnv.stdlib` hook.
# Expects: DIRENV_STDLIB_FILE, MOCK_CATALOG, MANIFEST_FILE, EXPECTED_ALPHA_TARGET.

set -euo pipefail

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
export XDG_DATA_HOME="$tmp/xdg-data"
mkdir -p "$HOME" "$XDG_DATA_HOME" "$tmp/repo/.agents"

ln -s "$MOCK_CATALOG" "$XDG_DATA_HOME/agent-skills-catalog"
cp "$MANIFEST_FILE" "$tmp/repo/.agents/skills.yaml"

watched=()
watch_file() { watched+=("$@"); }
orig_called=0
use_flake() { orig_called=$((orig_called + 1)); }

# Source twice to prove idempotent wrapping (no infinite recursion).
# shellcheck source=/dev/null
source "$DIRENV_STDLIB_FILE"
# shellcheck source=/dev/null
source "$DIRENV_STDLIB_FILE"

cd "$tmp/repo"
use_flake

[[ "$orig_called" -eq 1 ]]
[[ -L ".agents/skills/alpha" ]]
[[ "$(readlink ".agents/skills/alpha")" == "$EXPECTED_ALPHA_TARGET" ]]
[[ " ${watched[*]} " == *" .agents/skills.yaml "* ]]
[[ " ${watched[*]} " == *" $XDG_DATA_HOME/agent-skills-catalog/catalog.json "* ]]
