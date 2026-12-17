# skill-repo-fmt: pure-nixpkgs formatter runner for mkSkillRepoFlake.
# Reads JSON configuration from SKILL_REPO_FMT_CONFIG (or --config <file>)
# describing which formatters (`nixfmt`, `yamlfmt`, `shfmt`) are enabled and
# which top-level paths to exclude. Supports `--check` for offline flake checks.

usage() {
  cat <<'EOF'
Usage: skill-repo-fmt [--check] [--config <file>] [PATH...]

Formats (or checks formatting with --check) repository files using pure-nixpkgs
formatters configured for this skill repository.
EOF
}

check_mode=false
config_file="${SKILL_REPO_FMT_CONFIG:-}"
targets=()

while [ $# -gt 0 ]; do
  case $1 in
  --check)
    check_mode=true
    shift
    ;;
  --config)
    [ $# -ge 2 ] || {
      echo "skill-repo-fmt: --config requires an argument" >&2
      exit 2
    }
    config_file=$2
    shift 2
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  -*)
    echo "skill-repo-fmt: unknown option $1" >&2
    usage >&2
    exit 2
    ;;
  *)
    targets+=("$1")
    shift
    ;;
  esac
done

if [ -z "$config_file" ] || [ ! -f "$config_file" ]; then
  echo "skill-repo-fmt: missing formatter config file" >&2
  exit 2
fi

enable_nixfmt=$(jq -r '.nixfmt // false' "$config_file")
enable_yamlfmt=$(jq -r '.yamlfmt // false' "$config_file")
enable_shfmt=$(jq -r '.shfmt // false' "$config_file")

excludes=()
while IFS= read -r ex; do
  [ -n "$ex" ] && excludes+=("$ex")
done < <(jq -r '(.excludes // [])[]' "$config_file")

is_excluded() {
  local rel=${1#./} ex
  for ex in "${excludes[@]}"; do
    ex=${ex%/}
    if [ "$rel" = "$ex" ] || [[ $rel == "$ex"/* ]]; then
      return 0
    fi
  done
  return 1
}

all_files=()

collect_from_root() {
  local root=$1
  if (cd "$root" && git rev-parse --is-inside-work-tree >/dev/null 2>&1); then
    while IFS= read -r -d '' rel; do
      [ -f "$root/$rel" ] || continue
      is_excluded "$rel" && continue
      all_files+=("$root/$rel")
    done < <(cd "$root" && git ls-files -z --cached --others --exclude-standard)
  else
    # Fallback for Nix build sandboxes where the store source has no `.git`
    # directory and Nix has already filtered tracked flake files.
    while IFS= read -r -d '' path; do
      local rel=${path#"$root"/}
      is_excluded "$rel" && continue
      all_files+=("$path")
    done < <(find "$root" -type f -print0 | LC_ALL=C sort --zero-terminated)
  fi
}

if [ ${#targets[@]} -eq 0 ]; then
  collect_from_root "."
else
  for target in "${targets[@]}"; do
    if [ -f "$target" ]; then
      all_files+=("$target")
    elif [ -d "$target" ]; then
      collect_from_root "${target%/}"
    else
      echo "skill-repo-fmt: path not found: $target" >&2
      exit 2
    fi
  done
fi

nix_files=()
yaml_files=()
sh_files=()

for file in "${all_files[@]}"; do
  case "$file" in
  *.nix)
    [ "$enable_nixfmt" = true ] && nix_files+=("$file")
    ;;
  *.yaml | *.yml)
    [ "$enable_yamlfmt" = true ] && yaml_files+=("$file")
    ;;
  *.sh | *.bash)
    [ "$enable_shfmt" = true ] && sh_files+=("$file")
    ;;
  esac
done

failed=0

if [ ${#nix_files[@]} -gt 0 ]; then
  if [ "$check_mode" = true ]; then
    nixfmt --check "${nix_files[@]}" || failed=1
  else
    nixfmt "${nix_files[@]}" || failed=1
  fi
fi

if [ ${#yaml_files[@]} -gt 0 ]; then
  if [ "$check_mode" = true ]; then
    yamlfmt -lint "${yaml_files[@]}" || failed=1
  else
    yamlfmt "${yaml_files[@]}" || failed=1
  fi
fi

if [ ${#sh_files[@]} -gt 0 ]; then
  if [ "$check_mode" = true ]; then
    shfmt -i 2 -d "${sh_files[@]}" || failed=1
  else
    shfmt -i 2 -w "${sh_files[@]}" || failed=1
  fi
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi
