#!/usr/bin/env bats
# Inputs: AGY_WRAPPER — the temporary `agy` wrapper from scripts/agy.bash.
#
# Runs the wrapper in a throwaway git repository whose `.agents/skills/`
# links to skill folders outside it, with a stub `agy` as the next one on
# PATH that prints its arguments.
setup() {
  source "$BATS_HELPERS"
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL=/dev/null

  # The stub is the only other agy on PATH; the wrapper is run by path.
  # Drop any PATH directory holding a host-installed nix-devshell-cached-exports
  # so tests without a stub stay isolated from the host environment.
  mkdir -p "$BATS_TEST_TMPDIR/stub"
  printf '#!/bin/sh\nprintf "%%s\\n" "$@"\n' >"$BATS_TEST_TMPDIR/stub/agy"
  chmod u+x "$BATS_TEST_TMPDIR/stub/agy"
  local clean_path="" dir
  local -a dirs
  IFS=: read -r -a dirs <<<"$PATH"
  for dir in "${dirs[@]}"; do
    [ -n "$dir" ] || continue
    [ -x "$dir/nix-devshell-cached-exports" ] && continue
    clean_path="${clean_path:+$clean_path:}$dir"
  done
  PATH="$BATS_TEST_TMPDIR/stub${clean_path:+:$clean_path}"

  # Two skill packages laid out as the flake installs them.
  STORE=$(realpath "$BATS_TEST_TMPDIR")/store
  for pkg in pkg-b pkg-a; do
    mkdir -p "$STORE/$pkg/share/agent-skills"
  done
  for skill in one two; do
    mkdir -p "$STORE/pkg-a/share/agent-skills/$skill"
    touch "$STORE/pkg-a/share/agent-skills/$skill/SKILL.md"
  done
  mkdir -p "$STORE/pkg-b/share/agent-skills/three"
  touch "$STORE/pkg-b/share/agent-skills/three/SKILL.md"
  mkdir -p "$STORE/pkg-b/share/agent-skills/empty"

  REPO=$(realpath "$BATS_TEST_TMPDIR")/repo
  git init -q "$REPO"
  cd "$REPO"
}

link_skills() {
  mkdir -p .agents/skills
  ln -s "$STORE/pkg-b/share/agent-skills/three" .agents/skills/three
  ln -s "$STORE/pkg-a/share/agent-skills/one" .agents/skills/one
  ln -s "$STORE/pkg-a/share/agent-skills/two" .agents/skills/two
  ln -s "$STORE/pkg-b/share/agent-skills/empty" .agents/skills/empty
  mkdir -p .agents/skills/plain
  touch .agents/skills/plain/SKILL.md
}

@test "symlinked skills give sorted --add-dir flags then the arguments" {
  link_skills
  run "$AGY_WRAPPER" --print 'hello world'
  assert_success
  assert_output "$(printf '%s\n' \
    --add-dir "$STORE/pkg-a/share/agent-skills" \
    --add-dir "$STORE/pkg-b/share/agent-skills" \
    --print 'hello world')"
}

@test "skills.json lists each folder once, sorted" {
  link_skills
  run "$AGY_WRAPPER"
  assert_success
  run jq -c '.' .agents/skills.json
  assert_output "{\"entries\":[{\"path\":\"$STORE/pkg-a/share/agent-skills\"},{\"path\":\"$STORE/pkg-b/share/agent-skills\"}]}"
}

@test "recognizes both share/agent-skills and legacy share/claude-skills together" {
  mkdir -p "$STORE/pkg-legacy/share/claude-skills/legacy-one"
  touch "$STORE/pkg-legacy/share/claude-skills/legacy-one/SKILL.md"
  mkdir -p .agents/skills
  ln -s "$STORE/pkg-a/share/agent-skills/one" .agents/skills/one
  ln -s "$STORE/pkg-legacy/share/claude-skills/legacy-one" .agents/skills/legacy-one

  run "$AGY_WRAPPER" --print hi
  assert_success
  assert_output "$(printf '%s\n' \
    --add-dir "$STORE/pkg-a/share/agent-skills" \
    --add-dir "$STORE/pkg-legacy/share/claude-skills" \
    --print hi)"
  run jq -c '.' .agents/skills.json
  assert_output "{\"entries\":[{\"path\":\"$STORE/pkg-a/share/agent-skills\"},{\"path\":\"$STORE/pkg-legacy/share/claude-skills\"}]}"
}

@test "a second run leaves skills.json untouched" {
  link_skills
  run "$AGY_WRAPPER"
  assert_success
  touch -t 200001010000 .agents/skills.json
  before=$(stat -c %Y .agents/skills.json 2>/dev/null || stat -f %m .agents/skills.json)
  run "$AGY_WRAPPER"
  assert_success
  after=$(stat -c %Y .agents/skills.json 2>/dev/null || stat -f %m .agents/skills.json)
  assert_equal "$after" "$before"
  run ls -A .agents
  refute_output --partial ".skills.json."
}

@test "no .agents/skills passes the arguments through" {
  run "$AGY_WRAPPER" --print hi
  assert_success
  assert_output "$(printf '%s\n' --print hi)"
  assert_not_exist .agents
}

@test "a tracked skills.json is left as it is" {
  link_skills
  mkdir -p .agents
  printf '{"entries":[]}\n' >.agents/skills.json
  git add .agents/skills.json
  run "$AGY_WRAPPER"
  assert_success
  assert_equal "$(cat .agents/skills.json)" '{"entries":[]}'
  assert_output --partial "--add-dir"
}

@test "the exclude line is added once" {
  link_skills
  run "$AGY_WRAPPER"
  assert_success
  run "$AGY_WRAPPER"
  assert_success
  run grep -cxF /.agents/skills.json .git/info/exclude
  assert_output 1
}

@test "an exclude line inside a marked block doesn't count" {
  link_skills
  mkdir -p .git/info
  printf '# tool: begin\n/.agents/skills.json\n# tool: end' >.git/info/exclude
  run "$AGY_WRAPPER"
  assert_success
  run tail -n 1 .git/info/exclude
  assert_output /.agents/skills.json
  run grep -cxF /.agents/skills.json .git/info/exclude
  assert_output 2
}

@test "fails clearly when no other agy is on PATH" {
  mkdir -p "$BATS_TEST_TMPDIR/empty"
  run env PATH="$BATS_TEST_TMPDIR/empty" "$AGY_WRAPPER"
  assert_failure
  assert_output --partial "no other agy on PATH"
}

@test "delegates through nix-devshell-cached-exports --exec when supported" {
  link_skills
  cat >"$BATS_TEST_TMPDIR/stub/nix-devshell-cached-exports" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "--help" ]; then
  printf 'Usage: nix-devshell-cached-exports [--exec -- COMMAND [ARGS...]]\n'
  exit 0
fi
printf 'wrapper:%s\n' "$@"
EOF
  chmod u+x "$BATS_TEST_TMPDIR/stub/nix-devshell-cached-exports"

  run "$AGY_WRAPPER" --print 'hello world'
  assert_success
  if [ "$(uname -s)" = "Darwin" ] && [ -x /bin/zsh ]; then
    local base shim_dir
    base=${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || printf '/tmp')}
    shim_dir="${base%/}/agy-system-zsh-$(id -u)"
    assert_output "$(printf 'wrapper:%s\n' \
      --exec -- /bin/sh -c \
      'case "$PATH" in "$1:"*) ;; *) PATH="$1:$PATH" ;; esac; export SHELL=/bin/zsh PATH; shift; exec "$@"' \
      _ "$shim_dir" "$BATS_TEST_TMPDIR/stub/agy" \
      --add-dir "$STORE/pkg-a/share/agent-skills" \
      --add-dir "$STORE/pkg-b/share/agent-skills" \
      --print 'hello world')"
  else
    assert_output "$(printf 'wrapper:%s\n' \
      --exec -- "$BATS_TEST_TMPDIR/stub/agy" \
      --add-dir "$STORE/pkg-a/share/agent-skills" \
      --add-dir "$STORE/pkg-b/share/agent-skills" \
      --print 'hello world')"
  fi
}

@test "execs agy directly when nix-devshell-cached-exports lacks --exec" {
  link_skills
  cat >"$BATS_TEST_TMPDIR/stub/nix-devshell-cached-exports" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "--help" ]; then
  printf 'Usage: nix-devshell-cached-exports [--print-exports]\n'
  exit 0
fi
printf 'unexpected-wrapper:%s\n' "$@" >&2
exit 99
EOF
  chmod u+x "$BATS_TEST_TMPDIR/stub/nix-devshell-cached-exports"

  run "$AGY_WRAPPER" --print 'hello world'
  assert_success
  assert_output "$(printf '%s\n' \
    --add-dir "$STORE/pkg-a/share/agent-skills" \
    --add-dir "$STORE/pkg-b/share/agent-skills" \
    --print 'hello world')"
}

@test "skips an earlier agy wrapper on PATH instead of looping back to it" {
  link_skills
  mkdir -p "$BATS_TEST_TMPDIR/earlier" "$BATS_TEST_TMPDIR/self-bin"
  cat >"$BATS_TEST_TMPDIR/earlier/agy" <<'EOF'
#!/bin/sh
printf 'unexpected-earlier-wrapper\n' >&2
exit 99
EOF
  chmod u+x "$BATS_TEST_TMPDIR/earlier/agy"
  ln -s "$AGY_WRAPPER" "$BATS_TEST_TMPDIR/self-bin/agy"

  run env PATH="$BATS_TEST_TMPDIR/earlier:$BATS_TEST_TMPDIR/self-bin:$PATH" \
    "$BATS_TEST_TMPDIR/self-bin/agy" --print 'hello world'
  assert_success
  assert_output "$(printf '%s\n' \
    --add-dir "$STORE/pkg-a/share/agent-skills" \
    --add-dir "$STORE/pkg-b/share/agent-skills" \
    --print 'hello world')"
}

@test "fails instead of bouncing to an earlier agy wrapper when none follows" {
  mkdir -p "$BATS_TEST_TMPDIR/earlier" "$BATS_TEST_TMPDIR/self-bin"
  cat >"$BATS_TEST_TMPDIR/earlier/agy" <<'EOF'
#!/bin/sh
printf 'unexpected-earlier-wrapper\n' >&2
exit 99
EOF
  chmod u+x "$BATS_TEST_TMPDIR/earlier/agy"
  ln -s "$AGY_WRAPPER" "$BATS_TEST_TMPDIR/self-bin/agy"

  run env PATH="$BATS_TEST_TMPDIR/earlier:$BATS_TEST_TMPDIR/self-bin" \
    "$BATS_TEST_TMPDIR/self-bin/agy"
  assert_failure
  assert_output --partial "no other agy on PATH"
}

@test "sets SHELL=/bin/zsh and shims zsh on PATH on macOS without shadowing other Nix tools" {
  mkdir -p "$BATS_TEST_TMPDIR/nix-bin"
  printf '#!/bin/sh\nexit 0\n' >"$BATS_TEST_TMPDIR/nix-bin/zsh"
  printf '#!/bin/sh\nexit 0\n' >"$BATS_TEST_TMPDIR/nix-bin/bash"
  chmod u+x "$BATS_TEST_TMPDIR/nix-bin/zsh" "$BATS_TEST_TMPDIR/nix-bin/bash"

  cat >"$BATS_TEST_TMPDIR/stub/agy" <<'EOF'
#!/bin/sh
printf 'SHELL=%s\nZSH=%s\nZSH_TARGET=%s\nBASH=%s\nPATH=%s\n' \
  "$SHELL" \
  "$(command -v zsh)" \
  "$(realpath "$(command -v zsh)")" \
  "$(command -v bash)" \
  "$PATH"
EOF
  chmod u+x "$BATS_TEST_TMPDIR/stub/agy"

  run env SHELL=/etc/profiles/per-user/example/bin/zsh \
    TMPDIR="$BATS_TEST_TMPDIR/tmp" \
    PATH="$BATS_TEST_TMPDIR/stub:$BATS_TEST_TMPDIR/nix-bin:$PATH" \
    "$AGY_WRAPPER"
  assert_success
  if [ "$(uname -s)" = "Darwin" ] && [ -x /bin/zsh ]; then
    assert_line "SHELL=/bin/zsh"
    assert_line "ZSH=$BATS_TEST_TMPDIR/tmp/agy-system-zsh-$(id -u)/zsh"
    assert_line "ZSH_TARGET=/bin/zsh"
  else
    assert_line "SHELL=/etc/profiles/per-user/example/bin/zsh"
    assert_line "ZSH=$BATS_TEST_TMPDIR/nix-bin/zsh"
  fi
  assert_line "BASH=$BATS_TEST_TMPDIR/nix-bin/bash"
  assert_output --partial "$BATS_TEST_TMPDIR/nix-bin"
}
