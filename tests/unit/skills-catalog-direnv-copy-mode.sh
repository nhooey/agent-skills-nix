#!/usr/bin/env bash
# End-to-end check for `programs.agent-skills-nix.catalog.installMode = "copy"`
# via the evaluated Home Manager `programs.direnv.stdlib` hook.
# Expects: DIRENV_STDLIB_FILE, MOCK_CATALOG, MANIFEST_FILE, EXPECTED_ALPHA_TARGET.

set -euo pipefail

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
export XDG_DATA_HOME="$tmp/xdg-data"
export XDG_CACHE_HOME="$tmp/xdg-cache"
mkdir -p "$HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$tmp/repo/.agents"

ln -s "$MOCK_CATALOG" "$XDG_DATA_HOME/agent-skills-catalog"
cp --no-preserve=mode "$MANIFEST_FILE" "$tmp/repo/.agents/skills.yaml"

watched=()
watch_file() { watched+=("$@"); }
orig_called=0
use_flake() { orig_called=$((orig_called + 1)); }

# shellcheck source=/dev/null
source "$DIRENV_STDLIB_FILE"

cd "$tmp/repo"
use_flake

[[ "$orig_called" -eq 1 ]]
[[ ! -L ".agents/skills/alpha" ]]
[[ -d ".agents/skills/alpha" ]]
[[ -f ".agents/skills/alpha/SKILL.md" ]]
[[ -f ".agents/skills/alpha/.agent-skills-catalog-managed.json" ]]
[[ "$(jq -r '.store_path' ".agents/skills/alpha/.agent-skills-catalog-managed.json")" == "$EXPECTED_ALPHA_TARGET" ]]
[[ "$(jq -r '.install_mode' ".agents/skills/.agent-skills-catalog-state.json")" == "copy" ]]
[[ " ${watched[*]} " == *" .agents/skills.yaml "* ]]
[[ " ${watched[*]} " == *" $XDG_DATA_HOME/agent-skills-catalog/catalog.json "* ]]

# AGENT_SKILLS_HM_CATALOG overrides the watched Tier-1 catalog path.
watched=()
AGENT_SKILLS_HM_CATALOG="$MOCK_CATALOG" use_flake
[[ "$orig_called" -eq 2 ]]
[[ " ${watched[*]} " == *" $MOCK_CATALOG/catalog.json "* ]]

# Environment override switches back to symlink mode cleanly.
AGENT_SKILLS_INSTALL_MODE=symlink use_flake
[[ "$orig_called" -eq 3 ]]
[[ -L ".agents/skills/alpha" ]]
[[ "$(readlink ".agents/skills/alpha")" == "$EXPECTED_ALPHA_TARGET" ]]
