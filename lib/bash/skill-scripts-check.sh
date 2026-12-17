# skill-scripts-check: lint shipped shell scripts (`shellcheck`, optional
# `shfmt`) and Python scripts (`py_compile` + `ruff`) under `*/scripts/`.
# Skips cleanly when no shipped scripts are present.
# Needs coreutils, findutils, shellcheck, shfmt, ruff, and python3.

usage() {
  cat <<'EOF'
Usage: skill-scripts-check [OPTIONS] <SKILLS_PATH...>

Lints shipped shell scripts (shellcheck, optional shfmt) and Python scripts
(python3 py_compile + ruff) under each skill's scripts/ directory.
Skips cleanly with exit 0 when no scripts are shipped.

Options:
  --shellcheck-severity <level>  shellcheck minimum severity: style, info,
                                 warning, or error (default: style).
  --check-shfmt                  Also verify shell script formatting with
                                 `shfmt -i 2 -d`.
  --ruff-config <file>           Path to ruff config TOML (default: built-in).
  -h, --help                     Show this help text and exit.
EOF
}

shellcheck_severity="style"
check_shfmt=false
ruff_config="${SKILL_SCRIPTS_RUFF_CONFIG:-}"
targets=()

while [ $# -gt 0 ]; do
  case $1 in
  --shellcheck-severity)
    [ $# -ge 2 ] || {
      echo "skill-scripts-check: --shellcheck-severity requires an argument" >&2
      exit 2
    }
    shellcheck_severity=$2
    shift 2
    ;;
  --check-shfmt)
    check_shfmt=true
    shift
    ;;
  --ruff-config)
    [ $# -ge 2 ] || {
      echo "skill-scripts-check: --ruff-config requires an argument" >&2
      exit 2
    }
    ruff_config=$2
    shift 2
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  -*)
    echo "skill-scripts-check: unknown option $1" >&2
    usage >&2
    exit 2
    ;;
  *)
    targets+=("$1")
    shift
    ;;
  esac
done

case "$shellcheck_severity" in
style | info | warning | error) ;;
*)
  echo "skill-scripts-check: invalid --shellcheck-severity '$shellcheck_severity' (expected style, info, warning, or error)" >&2
  exit 2
  ;;
esac

if [ ${#targets[@]} -eq 0 ]; then
  echo "skill-scripts-check: pass at least one skill directory or package path" >&2
  usage >&2
  exit 2
fi

# Discover skill directories (matching internal.discoverSkills and packaged envs).
skill_dirs=()
for raw_target in "${targets[@]}"; do
  dir=${raw_target%/}
  if [ ! -d "$dir" ]; then
    echo "skill-scripts-check: directory not found: $raw_target" >&2
    exit 2
  fi
  if [ -f "$dir/SKILL.md" ]; then
    skill_dirs+=("$dir")
    continue
  fi
  scan_root=$dir
  if [ -d "$dir/share/agent-skills" ]; then
    scan_root="$dir/share/agent-skills"
  fi
  while IFS= read -r -d '' md; do
    skill_dirs+=("$(dirname "$md")")
  done < <(find -L "$scan_root" -name SKILL.md -type f -print0 | LC_ALL=C sort --zero-terminated)
done

shell_scripts=()
python_scripts=()

for skill_dir in "${skill_dirs[@]}"; do
  scripts_dir="$skill_dir/scripts"
  [ -d "$scripts_dir" ] || continue
  while IFS= read -r -d '' file; do
    base=$(basename "$file")
    case "$base" in
    .* | *-wrapped) continue ;;
    *.sh | *.bash)
      shell_scripts+=("$file")
      continue
      ;;
    *.py)
      python_scripts+=("$file")
      continue
      ;;
    esac
    if [ -x "$file" ]; then
      first_line=$(head -n 1 "$file" 2>/dev/null || true)
      if printf '%s\n' "$first_line" | grep -Eq '^#!.*[/ ](ba|da|k)?sh([[:space:]]|$)'; then
        shell_scripts+=("$file")
      elif printf '%s\n' "$first_line" | grep -Eq '^#!.*python[0-9.]*([[:space:]]|$)'; then
        python_scripts+=("$file")
      fi
    fi
  done < <(find -L "$scripts_dir" -name __pycache__ -prune -o -type f -print0 | LC_ALL=C sort --zero-terminated)
done

if [ ${#shell_scripts[@]} -eq 0 ] && [ ${#python_scripts[@]} -eq 0 ]; then
  echo "skill-scripts: no shipped shell or Python scripts found; skipping"
  exit 0
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

failed=0

if [ ${#shell_scripts[@]} -gt 0 ]; then
  if ! shellcheck --severity="$shellcheck_severity" "${shell_scripts[@]}"; then
    failed=1
  fi
  if [ "$check_shfmt" = true ]; then
    if ! shfmt -i 2 -d "${shell_scripts[@]}"; then
      failed=1
    fi
  fi
fi

if [ ${#python_scripts[@]} -gt 0 ]; then
  pycache_dir="$work/pycache"
  mkdir -p "$pycache_dir"
  for py_file in "${python_scripts[@]}"; do
    if ! python3 -I -X "pycache_prefix=$pycache_dir" -m py_compile "$py_file"; then
      failed=1
    fi
  done
  ruff_args=(check --no-cache --quiet)
  if [ -n "$ruff_config" ]; then
    ruff_args+=(--config "$ruff_config")
  fi
  if ! ruff "${ruff_args[@]}" "${python_scripts[@]}"; then
    failed=1
  fi
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi

printf 'skill-scripts: passed (%d shell script(s), %d Python script(s))\n' \
  "${#shell_scripts[@]}" "${#python_scripts[@]}"
