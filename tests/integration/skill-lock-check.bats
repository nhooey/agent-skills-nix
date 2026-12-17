#!/usr/bin/env bats
# Inputs: SKILL_LOCK_CHECK — path to skill-lock-check binary.
#         REPO_FLAKE_LOCK  — path to agent-skills-nix's own flake.lock.

setup() {
  source "$BATS_HELPERS"
}

write_lock() {
  local name=$1
  local dest="$BATS_TEST_TMPDIR/$name.lock"
  cat >"$dest"
  printf '%s\n' "$dest"
}

@test "deduplicated flake.lock with one agent-skills-nixpkgs input passes" {
  local lock
  lock=$(write_lock dedup <<'EOF'
{
  "nodes": {
    "agent-skills-nix": {
      "locked": { "owner": "nhooey", "repo": "agent-skills-nix", "rev": "aaa", "type": "github" }
    },
    "agent-skills-nixpkgs": {
      "inputs": {
        "agent-skills-nix": "agent-skills-nix",
        "coding-agent-skills": "coding-agent-skills",
        "git-skills": "git-skills"
      },
      "locked": { "owner": "nhooey", "repo": "agent-skills-nixpkgs", "rev": "bbb", "type": "github" }
    },
    "coding-agent-skills": {
      "inputs": { "agent-skills-nix": ["agent-skills-nixpkgs", "agent-skills-nix"] },
      "locked": { "owner": "nhooey", "repo": "coding-agent-skills", "rev": "ccc", "type": "github" }
    },
    "git-skills": {
      "inputs": { "agent-skills-nix": ["agent-skills-nixpkgs", "agent-skills-nix"] },
      "locked": { "owner": "nhooey", "repo": "git-skills", "rev": "ddd", "type": "github" }
    },
    "root": {
      "inputs": {
        "agent-skills-nix": ["agent-skills-nixpkgs", "agent-skills-nix"],
        "agent-skills-nixpkgs": "agent-skills-nixpkgs"
      }
    }
  },
  "root": "root",
  "version": 7
}
EOF
)

  run "$SKILL_LOCK_CHECK" "$lock"
  assert_success
  assert_output --partial "Skill lock check: PASS (3 skill repository nodes, no duplicates)"
}

@test "non-skill infrastructure duplicates are ignored" {
  local lock
  lock=$(write_lock infra <<'EOF'
{
  "nodes": {
    "devshell": {
      "locked": { "owner": "numtide", "repo": "devshell", "rev": "111", "type": "github" }
    },
    "devshell_2": {
      "locked": { "owner": "numtide", "repo": "devshell", "rev": "111", "type": "github" }
    },
    "flake-parts": {
      "locked": { "owner": "hercules-ci", "repo": "flake-parts", "rev": "222", "type": "github" }
    },
    "flake-parts_2": {
      "locked": { "owner": "hercules-ci", "repo": "flake-parts", "rev": "222", "type": "github" }
    },
    "systems": {
      "locked": { "owner": "nix-systems", "repo": "default", "rev": "333", "type": "github" }
    },
    "systems_2": {
      "locked": { "owner": "nix-systems", "repo": "default", "rev": "333", "type": "github" }
    },
    "document-skills": {
      "inputs": { "agent-skills-nix": "agent-skills-nix" },
      "locked": { "owner": "nhooey", "repo": "document-skills", "rev": "444", "type": "github" }
    },
    "root": { "inputs": {} }
  },
  "root": "root",
  "version": 7
}
EOF
)

  run "$SKILL_LOCK_CHECK" "$lock"
  assert_success
  assert_output --partial "PASS (1 skill repository nodes, no duplicates)"
}

@test "distinct subdirectory flakes in the same monorepo pass" {
  local lock
  lock=$(write_lock monorepo-ok <<'EOF'
{
  "nodes": {
    "humanizer": {
      "inputs": { "agent-skills-nix": "agent-skills-nix" },
      "locked": { "dir": "pkgs/humanizer", "owner": "nhooey", "repo": "agent-skills-nixpkgs", "rev": "111", "type": "github" }
    },
    "superpowers": {
      "inputs": { "agent-skills-nix": "agent-skills-nix" },
      "locked": { "dir": "pkgs/superpowers", "owner": "nhooey", "repo": "agent-skills-nixpkgs", "rev": "111", "type": "github" }
    },
    "root": { "inputs": {} }
  },
  "root": "root",
  "version": 7
}
EOF
)

  run "$SKILL_LOCK_CHECK" "$lock"
  assert_success
  assert_output --partial "PASS (2 skill repository nodes, no duplicates)"
}

@test "agent-skills-nix's own flake.lock passes" {
  run "$SKILL_LOCK_CHECK" "$REPO_FLAKE_LOCK"
  assert_success
  assert_output --partial "Skill lock check: PASS"
}

@test "numeric-suffix duplicate skill node fails" {
  local lock
  lock=$(write_lock dup-suffix <<'EOF'
{
  "nodes": {
    "coding-agent-skills": {
      "inputs": { "agent-skills-nix": "agent-skills-nix" },
      "locked": { "owner": "nhooey", "repo": "coding-agent-skills", "rev": "aaa", "type": "github" }
    },
    "coding-agent-skills_2": {
      "inputs": { "agent-skills-nix": "agent-skills-nix" },
      "locked": { "owner": "nhooey", "repo": "coding-agent-skills", "rev": "bbb", "type": "github" }
    },
    "root": { "inputs": {} }
  },
  "root": "root",
  "version": 7
}
EOF
)

  run "$SKILL_LOCK_CHECK" "$lock"
  assert_failure 1
  assert_output --partial "Skill lock check: FAIL"
  assert_output --partial "coding-agent-skills_2"
  assert_output --partial "nhooey/coding-agent-skills: coding-agent-skills, coding-agent-skills_2"
}

@test "standalone numeric-suffix skill node fails" {
  local lock
  lock=$(write_lock solo-suffix <<'EOF'
{
  "nodes": {
    "coding-agent-skills_2": {
      "inputs": { "agent-skills-nix": "agent-skills-nix" },
      "locked": { "owner": "nhooey", "repo": "coding-agent-skills", "rev": "bbb", "type": "github" }
    },
    "root": { "inputs": {} }
  },
  "root": "root",
  "version": 7
}
EOF
)

  run "$SKILL_LOCK_CHECK" "$lock"
  assert_failure 1
  assert_output --partial "Numeric-suffix skill nodes:"
  assert_output --partial "coding-agent-skills_2 -> nhooey/coding-agent-skills"
}

@test "two differently named nodes resolving to the same owner/repo fail" {
  local lock
  lock=$(write_lock dup-repo <<'EOF'
{
  "nodes": {
    "coding-agent-skills": {
      "inputs": { "agent-skills-nix": "agent-skills-nix" },
      "locked": { "owner": "nhooey", "repo": "coding-agent-skills", "rev": "aaa", "type": "github" }
    },
    "my-coding-copy": {
      "inputs": { "agent-skills-nix": "agent-skills-nix" },
      "locked": { "owner": "Nhooey", "repo": "coding-agent-skills", "rev": "bbb", "type": "github" }
    },
    "root": { "inputs": {} }
  },
  "root": "root",
  "version": 7
}
EOF
)

  run "$SKILL_LOCK_CHECK" "$lock"
  assert_failure 1
  assert_output --partial "Duplicate skill repositories:"
  assert_output --partial "nhooey/coding-agent-skills: coding-agent-skills, my-coding-copy"
}

@test "two nodes resolving to the same monorepo subdirectory fail" {
  local lock
  lock=$(write_lock dup-subdir <<'EOF'
{
  "nodes": {
    "humanizer": {
      "inputs": { "agent-skills-nix": "agent-skills-nix" },
      "locked": { "dir": "pkgs/humanizer", "owner": "nhooey", "repo": "agent-skills-nixpkgs", "rev": "111", "type": "github" }
    },
    "humanizer-alt": {
      "inputs": { "agent-skills-nix": "agent-skills-nix" },
      "locked": { "dir": "pkgs/humanizer", "owner": "nhooey", "repo": "agent-skills-nixpkgs", "rev": "222", "type": "github" }
    },
    "root": { "inputs": {} }
  },
  "root": "root",
  "version": 7
}
EOF
)

  run "$SKILL_LOCK_CHECK" "$lock"
  assert_failure 1
  assert_output --partial "nhooey/agent-skills-nixpkgs?dir=pkgs/humanizer: humanizer, humanizer-alt"
}

@test "--json emits structured report for pass and fail" {
  local lock
  lock=$(write_lock json-fail <<'EOF'
{
  "nodes": {
    "git-skills": {
      "locked": { "owner": "nhooey", "repo": "git-skills", "rev": "111", "type": "github" }
    },
    "git-skills_2": {
      "locked": { "owner": "nhooey", "repo": "git-skills", "rev": "222", "type": "github" }
    },
    "root": { "inputs": {} }
  },
  "root": "root",
  "version": 7
}
EOF
)

  run "$SKILL_LOCK_CHECK" --json "$lock"
  assert_failure 1
  assert_equal "$(jq -r .status <<<"$output")" "FAIL"
  assert_equal "$(jq -r '.numeric_suffix_nodes | length' <<<"$output")" "1"
  assert_equal "$(jq -r '.duplicate_repos | length' <<<"$output")" "1"
}

@test "missing or malformed lock file exits 2" {
  run "$SKILL_LOCK_CHECK" "$BATS_TEST_TMPDIR/does-not-exist.lock"
  assert_failure 2

  local bad
  bad=$(write_lock bad <<<'not-json')
  run "$SKILL_LOCK_CHECK" "$bad"
  assert_failure 2
}
