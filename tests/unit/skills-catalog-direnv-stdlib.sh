#!/usr/bin/env bash
# End-to-end check for the evaluated Home Manager `programs.direnv.stdlib` hook
# and the non-HM devShell onboarding hint helper.
# Expects: DIRENV_STDLIB_FILE, DEVSHELL_HINT_FILE, MOCK_CATALOG, MANIFEST_FILE,
#          EXPECTED_ALPHA_TARGET.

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

# ── Non-fatal fallback when Tier 1 & Tier 2 catalogs are missing ──────────
rm -f "$XDG_DATA_HOME/agent-skills-catalog"
rm -rf "$XDG_CACHE_HOME/agent-skills-catalog" "$tmp/repo/.agents/skills"

# Provide a stub `nix` binary that records whether `--fetch` triggered a build.
stub_bin="$tmp/stub-bin"
nix_log="$tmp/nix-calls.log"
mkdir -p "$stub_bin"
cat >"$stub_bin/nix" <<EOF
#!/bin/sh
set -eu
printf '%s\n' "\$*" >> "$nix_log"
out_link=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    --out-link) out_link="\$2"; shift 2 ;;
    *) shift ;;
  esac
done
rm -rf "\$out_link"
ln -s "$MOCK_CATALOG" "\$out_link"
EOF
chmod u+x "$stub_bin/nix"

# Default (--no-fetch): warns clearly, never invokes `nix`, and returns 0 so
# `use_flake` completes devShell activation.
err_file="$tmp/miss.stderr"
PATH="$stub_bin:$PATH" use_flake 2>"$err_file"
[[ "$orig_called" -eq 2 ]]
[[ ! -e "$nix_log" ]]
grep -q "direnv: warning: skills catalog reconciliation failed; continuing devShell activation" "$err_file"
grep -q "nix run github:nhooey/agent-skills-nix#reconcile" "$err_file"

# Unknown skill in Tier 1 catalog under default --no-fetch: also non-fatal.
ln -s "$MOCK_CATALOG" "$XDG_DATA_HOME/agent-skills-catalog"
printf 'extra:\n  - missing-skill\n' >"$tmp/repo/.agents/skills.yaml"
err_unknown="$tmp/unknown.stderr"
PATH="$stub_bin:$PATH" use_flake 2>"$err_unknown"
[[ "$orig_called" -eq 3 ]]
[[ ! -e "$nix_log" ]]
grep -q "direnv: warning: skills catalog reconciliation failed; continuing devShell activation" "$err_unknown"

# Opt-in AGENT_SKILLS_AUTO_FETCH=1 passes `--fetch` and reconciles via Tier 3.
rm -f "$XDG_DATA_HOME/agent-skills-catalog"
cp --no-preserve=mode "$MANIFEST_FILE" "$tmp/repo/.agents/skills.yaml"
AGENT_SKILLS_AUTO_FETCH=1 PATH="$stub_bin:$PATH" use_flake
[[ "$orig_called" -eq 4 ]]
[[ -f "$nix_log" ]]
[[ -L ".agents/skills/alpha" ]]
[[ "$(readlink ".agents/skills/alpha")" == "$EXPECTED_ALPHA_TARGET" ]]

# ── Non-HM devShell onboarding hint ───────────────────────────────────────
hint_repo="$tmp/hint-repo"
mkdir -p "$hint_repo/.agents"
cp "$MANIFEST_FILE" "$hint_repo/.agents/skills.yaml"

# 1. Non-HM user with unreconciled `.agents/skills/`: emits one concise hint and exits 0.
hint_err="$tmp/hint.stderr"
(
  cd "$hint_repo"
  export XDG_DATA_HOME="$tmp/empty-xdg-data"
  mkdir -p "$XDG_DATA_HOME"
  # shellcheck source=/dev/null
  source "$DEVSHELL_HINT_FILE"
) 2>"$hint_err"
[[ "$(wc -l <"$hint_err" | tr -d '[:space:]')" -eq 1 ]]
grep -q "nix run github:nhooey/agent-skills-nix#reconcile" "$hint_err"

# 2. Silent when AGENT_SKILLS_NO_HINT=1.
hint_disabled="$tmp/hint-disabled.stderr"
(
  cd "$hint_repo"
  export XDG_DATA_HOME="$tmp/empty-xdg-data"
  export AGENT_SKILLS_NO_HINT=1
  # shellcheck source=/dev/null
  source "$DEVSHELL_HINT_FILE"
) 2>"$hint_disabled"
[[ ! -s "$hint_disabled" ]]

# 3. Silent when Home Manager catalog exists.
hint_hm="$tmp/hint-hm.stderr"
mkdir -p "$tmp/hm-xdg-data"
ln -s "$MOCK_CATALOG" "$tmp/hm-xdg-data/agent-skills-catalog"
(
  cd "$hint_repo"
  export XDG_DATA_HOME="$tmp/hm-xdg-data"
  # shellcheck source=/dev/null
  source "$DEVSHELL_HINT_FILE"
) 2>"$hint_hm"
[[ ! -s "$hint_hm" ]]

# 4. Silent once `.agents/skills/.agent-skills-catalog-state.json` exists.
mkdir -p "$hint_repo/.agents/skills"
printf '{}\n' >"$hint_repo/.agents/skills/.agent-skills-catalog-state.json"
hint_reconciled="$tmp/hint-reconciled.stderr"
(
  cd "$hint_repo"
  export XDG_DATA_HOME="$tmp/empty-xdg-data"
  # shellcheck source=/dev/null
  source "$DEVSHELL_HINT_FILE"
) 2>"$hint_reconciled"
[[ ! -s "$hint_reconciled" ]]

# 5. Silent when `.agents/skills.yaml` is absent.
no_manifest_repo="$tmp/no-manifest-repo"
mkdir -p "$no_manifest_repo"
hint_no_manifest="$tmp/hint-no-manifest.stderr"
(
  cd "$no_manifest_repo"
  export XDG_DATA_HOME="$tmp/empty-xdg-data"
  # shellcheck source=/dev/null
  source "$DEVSHELL_HINT_FILE"
) 2>"$hint_no_manifest"
[[ ! -s "$hint_no_manifest" ]]
