# Pure helpers for validating, normalizing, resolving, and discovering
# `check-fragments.yaml` catalogs across skill builders (`mkSkill`,
# `mkSkillFlake`, `mkAllSkillsFlake`, `mkSkillRepoFlake`, `mkSkillsEnv`,
# `withNamePrefix`, `mkAggregateSkillsFlake`, `mkCombination`).
#
# Single-source contract matching `norma`'s `flakeModules.default`
# (`entry.passthru.checkFragments`): every attached `passthru.checkFragments`
# value is coercible to a single file or directory path via `"${v}"` (a Nix
# path, derivation, non-empty string, or path-like attrset with `outPath` or
# `__toString`). Absent catalogs are omitted from `passthru` (never set to
# `null`), so `entry.passthru ? checkFragments` is true iff a concrete catalog
# is attached.
{ lib }:
let
  # True when `v` is a single check-fragments catalog reference suitable for
  # `passthru.checkFragments` (interpolable as `"${v}"` in `norma.catalogs`).
  isSource =
    v:
    builtins.isPath v
    || lib.isDerivation v
    || (builtins.isString v && v != "")
    || (builtins.isAttrs v && (v ? outPath || v ? __toString));

  # Validate a single (already-resolved, non-null) check-fragments source.
  assertValidSource =
    label: v:
    assert lib.assertMsg (isSource v) (
      "${label}: checkFragments must be a path, derivation, non-empty string, "
      + "or path-like attrset (`outPath`/`__toString`), got ${builtins.typeOf v}"
    );
    v;

  # Boolean assertion helper for nullable single check-fragments sources.
  assertValidOrNull =
    label: v:
    if v == null then
      true
    else
      lib.assertMsg (isSource v) (
        "${label}: checkFragments must be a path, derivation, non-empty string, "
        + "or path-like attrset (`outPath`/`__toString`), got ${builtins.typeOf v}"
      );

  # Resolve a per-system or static check-fragments entry (nullable).
  # Accepts `null`, a valid source, or a function `pkgs -> source | null`.
  resolveEntry =
    label: pkgs: raw:
    if raw == null then
      null
    else
      let
        resolved = if builtins.isFunction raw then raw pkgs else raw;
      in
      if resolved == null then null else assertValidSource label resolved;

  # Normalize a multi-skill `checkFragments` argument into an attrset:
  #   - `null` or `{ }` → `{ }`
  #   - single source or function (`pkgs -> ...`) → `{ default = raw; }`
  #   - plain attrset → validated key-value map (`default` + per-skill keys)
  normalizeMap =
    label: raw:
    if raw == null then
      { }
    else if isSource raw || builtins.isFunction raw then
      { default = raw; }
    else if builtins.isAttrs raw then
      let
        invalidKeys = lib.filter (
          k:
          let
            v = raw.${k};
          in
          !(v == null || isSource v || builtins.isFunction v)
        ) (builtins.attrNames raw);
      in
      assert lib.assertMsg (invalidKeys == [ ]) (
        "${label}: invalid checkFragments value for key(s) ${lib.concatStringsSep ", " invalidKeys}; "
        + "expected null, a path, derivation, non-empty string, path-like attrset, or `pkgs -> ...` function"
      );
      raw
    else
      throw (
        "${label}: checkFragments must be null, a path/derivation/string, "
        + "a `pkgs -> ...` function, or an attrset mapping skill names (and "
        + "optional `default`) to check-fragments sources; got ${builtins.typeOf raw}"
      );

  # Attach `passthru.checkFragments` iff `v` is non-null.
  passthroughAttrs = v: lib.optionalAttrs (v != null) { checkFragments = v; };

  # Deduplicate a list of non-null check-fragments sources by their stringified
  # path (preserving original Nix values and string context). Returns the unique
  # source when every member carrying checkFragments agrees on a single catalog;
  # returns `null` when 0 or 2+ distinct catalogs exist.
  uniqueOrNull =
    sources:
    let
      deduped = lib.foldl' (
        acc: src:
        let
          key = builtins.unsafeDiscardStringContext "${src}";
        in
        if acc ? ${key} then acc else acc // { ${key} = src; }
      ) { } sources;
      vals = builtins.attrValues deduped;
    in
    if builtins.length vals == 1 then builtins.head vals else null;

  # Discover canonical `check-fragments.yaml` files inside a directory (e.g.
  # `./linters`):
  #   - `<dir>/check-fragments.yaml`          → `default`
  #   - `<dir>/<skill>/check-fragments.yaml`  → `<skill>`
  # Returns an attrset ready to pass directly as `checkFragments` to
  # `mkAllSkillsFlake` or `mkSkillRepoFlake`.
  discoverCheckFragments =
    dir:
    let
      entries = builtins.readDir dir;
      subdirs = builtins.attrNames (lib.filterAttrs (_: t: t == "directory") entries);
      rootFile = dir + "/check-fragments.yaml";
      hasRoot = builtins.pathExists rootFile;
      perSkill = lib.listToAttrs (
        lib.concatMap (
          n:
          let
            candidate = dir + "/${n}/check-fragments.yaml";
          in
          lib.optional (builtins.pathExists candidate) {
            name = n;
            value = candidate;
          }
        ) subdirs
      );
    in
    assert lib.assertMsg (!(hasRoot && perSkill ? default))
      "discoverCheckFragments: directory contains both check-fragments.yaml and default/check-fragments.yaml";
    lib.optionalAttrs hasRoot { default = rootFile; } // perSkill;
in
{
  inherit
    isSource
    assertValidSource
    assertValidOrNull
    resolveEntry
    normalizeMap
    passthroughAttrs
    uniqueOrNull
    discoverCheckFragments
    ;
}
