# shellcheck shell=bash
# shellcheck disable=SC2154 # out is set by stdenv
#
# withNamePrefix's installPhase (lib/with-name-prefix.nix), sourced from
# it after `pkgs.replaceVars` fills each placeholder below with a value
# escaped by `lib.escapeShellArg`:
#
#   srcRoot                 the input skill's store path
#   oldName                 the input skill's name
#   newName                 the prefixed name
#   normalizeFrontmatterAwk lib/normalize-frontmatter.nix, as a file
#   contentHashBash         ./content-hash.bash, as a file
runHook preInstall
src_root=@srcRoot@
old_name=@oldName@
new_name=@newName@
normalize_frontmatter_awk=@normalizeFrontmatterAwk@
if [ -d "$src_root/share/agent-skills/$old_name" ]; then
  srcDir="$src_root/share/agent-skills/$old_name"
else
  srcDir="$src_root/share/claude-skills/$old_name"
fi
dstDir=$out/share/agent-skills/$new_name
mkdir -p "$dstDir"
cp -rL --no-preserve=mode,ownership "$srcDir/." "$dstDir/"
chmod -R u+w "$dstDir"

# Rewrite SKILL.md frontmatter `name:` via the shared normalize
# pass (lib/normalize-frontmatter.nix) — the same script mkSkill
# uses, so the fenced-block contract stays defined in one place.
awk -v newname="$new_name" \
  -f "$normalize_frontmatter_awk" \
  "$dstDir/SKILL.md" >"$dstDir/SKILL.md.tmp"
mv "$dstDir/SKILL.md.tmp" "$dstDir/SKILL.md"
chmod 644 "$dstDir/SKILL.md"

# Sentinel: rewrite `skillName`, and a recorded `contentHash` as
# a hash of the original's and the new name (see
# lib/bash/content-hash.bash): the copied files carry the
# original build's store paths, so hashing them would tie the
# hash to its nixpkgs. Everything else stays verbatim so
# `originalSkillName`, `managedBy*`, and `version` still trace
# back to the original lineage. mkSkill guarantees the file
# exists, but the `-f` guard keeps us robust if the input was
# hand-built without one.
sentinel_file=@sentinelFile@
legacy_sentinel_file=@legacySentinelFile@
sentinel_in=""
if [ -f "$dstDir/$sentinel_file" ]; then
  sentinel_in="$dstDir/$sentinel_file"
# Legacy sentinel filename read when wrapping a skill built before the rename.
elif [ -f "$dstDir/$legacy_sentinel_file" ]; then
  sentinel_in="$dstDir/$legacy_sentinel_file"
fi
if [ -n "$sentinel_in" ]; then
  # shellcheck source=/dev/null # a store path
  source @contentHashBash@
  old_hash=$(jq -r '.contentHash // empty' "$sentinel_in")
  new_hash=""
  if [ -n "$old_hash" ]; then
    new_hash=$(content_hash_extend "$old_hash" "skillName $new_name")
  fi
  jq --arg n "$new_name" --arg h "$new_hash" \
    '.skillName = $n | if $h == "" then . else .contentHash = $h end' \
    "$sentinel_in" \
    >"$dstDir/$sentinel_file.tmp"
  mv "$dstDir/$sentinel_file.tmp" \
    "$dstDir/$sentinel_file"
  chmod u=rw,go=r "$dstDir/$sentinel_file"
  if [ "$sentinel_in" != "$dstDir/$sentinel_file" ]; then
    rm -f "$sentinel_in"
  fi
fi
runHook postInstall
