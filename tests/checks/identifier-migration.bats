#!/usr/bin/env bats
# Inputs:
#   CLI                     — packages.agent-skills-nix/bin/agent-skills-nix
#   RECONCILE_ALL_APP       — multi-skill reconcile (alpha, beta)
#   INSTALL_ALL_APP         — multi-skill install (alpha, beta)
#   ROOT_CHECK_DEPENDENCIES — root-check-dependencies binary
#   ALPHA_PKG, BETA_PKG     — single-skill store outputs
#   ALL_SKILLS              — multi-skill env store output

setup() {
  source "$BATS_HELPERS"
  export HOME="$BATS_TEST_TMPDIR/home"
  export XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/xdg"
  export CLAUDE_CONFIG_DIR="$HOME/.claude"
  export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
  mkdir -p "$HOME" "$XDG_CONFIG_HOME"
  git config --global user.name test
  git config --global user.email test@example.invalid
  git config --global init.defaultBranch main
}

make_repo() {
  local dir=$1 origin=$2
  mkdir -p "$dir"
  git -C "$dir" init -q
  git -C "$dir" remote add origin "$origin"
}

@test "reconcile migrates old lock, sweeps old-sentinel skill, and writes new lock" {
  local target="$BATS_TEST_TMPDIR/target"
  local gcroots="$BATS_TEST_TMPDIR/gcroots"
  local fake_store="$BATS_TEST_TMPDIR/fake-store/old-stray"
  mkdir -p "$target" "$gcroots" "$fake_store"

  # Stray skill carrying the legacy sentinel and former upstream URL.
  printf '# Old stray\n' >"$fake_store/SKILL.md"
  printf '{"schemaVersion":2,"managedBy":"github:nhooey/agent-skill-flake","skillName":"old-stray"}\n' \
    >"$fake_store/.agent-skill-flake-managed.json"
  ln -s "$fake_store" "$target/old-stray"

  # Legacy lock holding another owner's entry so we verify preservation.
  cat >"$target/.agent-skill-flake-lock.json" <<'JSON'
{
  "schemaVersion": 1,
  "skills": {
    "other-skill": {
      "installedBy": "other-owner",
      "storePath": "/nix/store/00000000000000000000000000000000-other"
    }
  }
}
JSON

  run "$RECONCILE_ALL_APP" --scope=custom --root="$target" --gcroots-dir="$gcroots"
  assert_success

  # New lock written, old lock removed, other owner's entry preserved.
  assert [ -f "$target/.agent-skills-nix-lock.json" ]
  refute [ -e "$target/.agent-skill-flake-lock.json" ]
  run jq -r '.skills["other-skill"].installedBy' "$target/.agent-skills-nix-lock.json"
  assert_output "other-owner"

  # Old-sentinel stray swept; declared skills installed with new sentinel.
  refute [ -e "$target/old-stray" ]
  refute [ -L "$target/old-stray" ]
  assert [ -f "$target/alpha/.agent-skills-nix-managed.json" ]
  assert [ -f "$target/beta/.agent-skills-nix-managed.json" ]
}

@test "legacy user-global and local config paths are read with one notice line" {
  local repo="$BATS_TEST_TMPDIR/repo-cfg"
  local gcroots="$BATS_TEST_TMPDIR/gcroots-cfg"
  mkdir -p "$XDG_CONFIG_HOME/agent-skill-flake" "$gcroots"
  make_repo "$repo" "git@github.com:acme/widget.git"

  cat >"$XDG_CONFIG_HOME/agent-skill-flake/config.toml" <<TOML
[repo."github.com/acme/widget"]
skills = ["$ALPHA_PKG"]

[agents.claude-code]
trusted-dirs = ["~/projects"]
TOML

  # config show reads the legacy file and prints one move notice on stderr.
  local out_json err_txt
  out_json="$BATS_TEST_TMPDIR/show.json"
  err_txt="$BATS_TEST_TMPDIR/show.err"
  "$CLI" config show >"$out_json" 2>"$err_txt"
  run jq -r '.agents["claude-code"]["trusted-dirs"][0]' "$out_json"
  assert_output "~/projects"
  run cat "$err_txt"
  assert_output --partial "agent-skill-flake/config.toml"
  assert_output --partial "agent-skills-nix/config.toml"

  # sync-project applies the legacy global config.
  run bash -c 'cd "$1" && "$2" sync-project --gcroots-dir="$3"' _ "$repo" "$CLI" "$gcroots"
  assert_success
  assert_output --partial "agent-skill-flake/config.toml"
  assert_output --partial "agent-skills-nix/config.toml"
  assert [ -L "$repo/.agents/skills/alpha" ]
  assert [ -f "$repo/.agents/skills/.agent-skills-nix-lock.json" ]

  # Legacy local config overrides when new local config is absent.
  mkdir -p "$repo/.config/agent-skill-flake"
  cat >"$repo/.config/agent-skill-flake/config.local.toml" <<TOML
skills = ["$BETA_PKG"]
TOML

  run bash -c 'cd "$1" && "$2" sync-project --gcroots-dir="$3"' _ "$repo" "$CLI" "$gcroots"
  assert_success
  assert_output --partial ".config/agent-skill-flake/config.local.toml"
  assert_output --partial ".config/agent-skills-nix/config.local.toml"
  assert [ -L "$repo/.agents/skills/beta" ]
  refute [ -L "$repo/.agents/skills/alpha" ]
}

@test "legacy AGENT_SKILL_FLAKE_* env vars work when AGENT_SKILLS_NIX_* are unset" {
  local repo="$BATS_TEST_TMPDIR/repo-env"
  local personal="$BATS_TEST_TMPDIR/personal-env"
  local gcroots="$BATS_TEST_TMPDIR/gcroots-env"
  mkdir -p "$personal/alpha" "$gcroots"
  make_repo "$repo" "git@github.com:acme/env.git"
  printf -- '---\nname: alpha\n---\nDifferent content\n' >"$personal/alpha/SKILL.md"

  run env \
    -u AGENT_SKILLS_NIX_PERSONAL_DIR \
    -u AGENT_SKILLS_NIX_PERSONAL_UPDATE_COMMAND \
    -u AGENT_SKILLS_NIX_PROJECT_UPDATE_COMMAND \
    AGENT_SKILL_FLAKE_PERSONAL_DIR="$personal" \
    AGENT_SKILL_FLAKE_PERSONAL_UPDATE_COMMAND="my-personal-cmd" \
    AGENT_SKILL_FLAKE_PROJECT_UPDATE_COMMAND="my-project-cmd" \
    bash -c 'cd "$1" && "$2" --scope=project --gcroots-dir="$3"' _ "$repo" "$RECONCILE_ALL_APP" "$gcroots"
  assert_success
  assert_output --partial "my-personal-cmd"
  assert_output --partial "my-project-cmd"

  # New env vars take precedence over legacy ones.
  run env \
    AGENT_SKILLS_NIX_PERSONAL_DIR="$personal" \
    AGENT_SKILL_FLAKE_PERSONAL_DIR="/nonexistent" \
    AGENT_SKILLS_NIX_PERSONAL_UPDATE_COMMAND="new-personal-cmd" \
    AGENT_SKILL_FLAKE_PERSONAL_UPDATE_COMMAND="old-personal-cmd" \
    AGENT_SKILLS_NIX_PROJECT_UPDATE_COMMAND="new-project-cmd" \
    AGENT_SKILL_FLAKE_PROJECT_UPDATE_COMMAND="old-project-cmd" \
    bash -c 'cd "$1" && "$2" --scope=project --gcroots-dir="$3"' _ "$repo" "$RECONCILE_ALL_APP" "$gcroots"
  assert_success
  assert_output --partial "new-personal-cmd"
  assert_output --partial "new-project-cmd"
  refute_output --partial "old-personal-cmd"
  refute_output --partial "old-project-cmd"
}

@test "root-check-dependencies migrates <git-common-dir>/agent-skill-flake to agent-skills-nix" {
  local repo="$BATS_TEST_TMPDIR/repo-rcd"
  local bin="$BATS_TEST_TMPDIR/bin"
  local store="$BATS_TEST_TMPDIR/store"
  mkdir -p "$bin" "$store"
  make_repo "$repo" "git@github.com:acme/rcd.git"
  printf '{ }\n' >"$repo/flake.nix"
  git -C "$repo" add flake.nix
  git -C "$repo" commit -qm init

  cat >"$bin/nix" <<STUB
#!/usr/bin/env bash
case "\$1 \$2" in
"config show") printf 'true\n' ;;
"eval --raw")
  listing="$store/listing"
  printf '/nix/store/a.drv\n' >"\$listing"
  printf '%s' "\$listing"
  ;;
esac
STUB
  cat >"$bin/nix-store" <<'STUB'
#!/usr/bin/env bash
[ "$1" = --add-root ] && ln -sfn "${!#}" "$2"
STUB
  chmod u+x "$bin/nix" "$bin/nix-store"

  mkdir -p "$repo/.git/agent-skill-flake"
  printf 'old-stamp\n' >"$repo/.git/agent-skill-flake/check-dependencies.stamp"

  run env PATH="$bin:$PATH" "$ROOT_CHECK_DEPENDENCIES" --flake="$repo" --system=x86_64-linux
  assert_success
  refute [ -e "$repo/.git/agent-skill-flake" ]
  assert [ -d "$repo/.git/agent-skills-nix" ]
  assert [ -L "$repo/.git/agent-skills-nix/check-dependencies" ]
}

@test "apply removes legacy hook.agent-skill-flake-sync.* when writing hook.agent-skills-nix-sync.*" {
  git config --global hook.agent-skill-flake-sync.event post-checkout
  git config --global hook.agent-skill-flake-sync.command "agent-skill-flake sync-project --from-hook"

  run "$CLI" apply
  assert_success

  run git config --global --get hook.agent-skills-nix-sync.event
  assert_output "post-checkout"
  run git config --global --get hook.agent-skills-nix-sync.command
  assert_output "agent-skills-nix sync-project --from-hook"
  run git config --global --get-regexp '^hook\.agent-skill-flake-sync\.'
  assert_failure
}

@test "project layout uses .pre-agent-skills-nix backup suffix and leaves existing .pre-agent-skill-flake alone" {
  local repo="$BATS_TEST_TMPDIR/repo-bak"
  local gcroots="$BATS_TEST_TMPDIR/gcroots-bak"
  mkdir -p "$gcroots"
  make_repo "$repo" "git@github.com:acme/bak.git"
  mkdir -p "$repo/.claude"
  printf 'old backup\n' >"$repo/.claude/skills.pre-agent-skill-flake"
  printf 'custom file\n' >"$repo/.claude/skills"

  run bash -c 'cd "$1" && "$2" --scope=project --gcroots-dir="$3"' _ "$repo" "$INSTALL_ALL_APP" "$gcroots"
  assert_success

  assert [ -f "$repo/.claude/skills.pre-agent-skills-nix" ]
  assert_equal "$(cat "$repo/.claude/skills.pre-agent-skills-nix")" "custom file"
  assert [ -f "$repo/.claude/skills.pre-agent-skill-flake" ]
  assert_equal "$(cat "$repo/.claude/skills.pre-agent-skill-flake")" "old backup"
  assert [ -L "$repo/.claude/skills" ]
}
