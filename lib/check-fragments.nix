# Pure helpers for validating, normalizing, resolving, merging, and discovering
# `check-fragments.yaml` catalogs across skill builders (`mkSkill`,
# `mkSkillFlake`, `mkAllSkillsFlake`, `mkSkillRepoFlake`, `mkSkillsEnv`,
# `withNamePrefix`, `mkAggregateSkillsFlake`, `mkCombination`).
#
# Single-skill vs. multi-skill contract matching `norma`'s `flakeModules.default`:
#   - Single-skill derivations attach singular `passthru.checkFragments` (a
#     single Nix path, derivation, non-empty string, or path-like attrset with
#     `outPath` or `__toString`), omitted when absent.
#   - Multi-skill derivations attach lossless `passthru.checkFragmentsBySkill`
#     (`{ <skill-name> = <source>; }`), omitted when empty, and never attach
#     singular `passthru.checkFragments`.
{ lib }:
let
  # True when `v` is a single check-fragments catalog reference suitable for
  # `passthru.checkFragments` / `passthru.checkFragmentsBySkill` entries
  # (interpolable as `"${v}"` in `norma.catalogs`).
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

  # Normalize a multi-skill `checkFragments` / `checkFragmentsBySkill` argument
  # into a per-skill attrset:
  #   - `null` or `{ }` → `{ }`
  #   - plain attrset mapping skill names to `null`, a source, or `pkgs -> ...`
  # Single-catalog values and legacy `default` root keys fail evaluation.
  normalizeMap =
    label: raw:
    if raw == null then
      { }
    else if isSource raw || builtins.isFunction raw || !(builtins.isAttrs raw) then
      throw (
        "${label}: checkFragments must be null or an attrset mapping skill names "
        + "to check-fragments sources (single-catalog and legacy `default` root "
        + "catalogs are unsupported); got ${builtins.typeOf raw}"
      )
    else
      let
        invalidKeys = lib.filter (
          k:
          let
            v = raw.${k};
          in
          !(v == null || isSource v || builtins.isFunction v)
        ) (builtins.attrNames raw);
      in
      assert lib.assertMsg (!(raw ? default)) (
        "${label}: legacy `default` key in checkFragments is unsupported; "
        + "key check-fragments catalogs by skill name instead"
      );
      assert lib.assertMsg (invalidKeys == [ ]) (
        "${label}: invalid checkFragments value for key(s) ${lib.concatStringsSep ", " invalidKeys}; "
        + "expected null, a path, derivation, non-empty string, path-like attrset, or `pkgs -> ...` function"
      );
      raw;

  # Validate an already-resolved `{ <skill-name> = <source>; }` map.
  validateBySkillMap =
    label: bySkill:
    if !(builtins.isAttrs bySkill) || isSource bySkill then
      throw (
        "${label}: checkFragmentsBySkill must be an attrset mapping skill names "
        + "to check-fragments sources; got ${builtins.typeOf bySkill}"
      )
    else
      let
        invalidKeys = lib.filter (k: !(isSource bySkill.${k})) (builtins.attrNames bySkill);
      in
      assert lib.assertMsg (!(bySkill ? default)) (
        "${label}: legacy `default` key in checkFragmentsBySkill is unsupported; "
        + "key check-fragments catalogs by skill name instead"
      );
      assert lib.assertMsg (invalidKeys == [ ]) (
        "${label}: invalid checkFragmentsBySkill value for key(s) ${lib.concatStringsSep ", " invalidKeys}; "
        + "expected a path, derivation, non-empty string, or path-like attrset"
      );
      bySkill;

  # Attach singular `passthru.checkFragments` iff `v` is non-null.
  passthroughAttrs = v: lib.optionalAttrs (v != null) { checkFragments = v; };

  # Attach plural `passthru.checkFragmentsBySkill` iff `bySkill` is non-empty.
  passthroughBySkillAttrs =
    bySkill: lib.optionalAttrs (bySkill != { }) { checkFragmentsBySkill = bySkill; };

  # Re-key a `{ <skill-name> = <source>; }` map with `<prefix>-`.
  prefixBySkillMap =
    prefix: bySkill: lib.mapAttrs' (k: v: lib.nameValuePair "${prefix}-${k}" v) bySkill;

  # Losslessly merge `{ <skill-name> = <source>; }` maps, preserving original
  # Nix values and string context. Duplicate keys pointing to the same path
  # deduplicate idempotently; conflicting paths fail evaluation.
  mergeBySkillMaps =
    label: maps:
    let
      mergeEntry =
        acc: skillName: src:
        let
          valid = assertValidSource "${label} (${skillName})" src;
          newPath = builtins.unsafeDiscardStringContext "${valid}";
        in
        if acc ? ${skillName} then
          let
            existingPath = builtins.unsafeDiscardStringContext "${acc.${skillName}}";
          in
          if existingPath == newPath then
            acc
          else
            throw (
              "${label}: conflicting check-fragments catalogs for skill '${skillName}': "
              + "${existingPath} vs ${newPath}"
            )
        else
          acc // { ${skillName} = valid; };
    in
    lib.foldl' (
      acc: mapEntry: lib.foldl' (a: k: mergeEntry a k mapEntry.${k}) acc (builtins.attrNames mapEntry)
    ) { } maps;

  # Collect a lossless `{ <skill-name> = <source>; }` map from `[ { name; drv; } ]`
  # member records, merging both nested `drv.passthru.checkFragmentsBySkill` and
  # singular `drv.passthru.checkFragments` (keyed by `m.name` / `flakeSkillName`).
  collectFromMembers =
    label: members:
    let
      memberMaps = lib.concatMap (
        m:
        let
          inherit (m) drv;
          memberName = m.name or drv.passthru.flakeSkillName;
          nestedRaw = drv.passthru.checkFragmentsBySkill or null;
          nested =
            if nestedRaw == null then [ ] else [ (validateBySkillMap "${label} (${memberName})" nestedRaw) ];
          singularRaw = drv.passthru.checkFragments or null;
          singular = lib.optional (singularRaw != null) { ${memberName} = singularRaw; };
        in
        nested ++ singular
      ) members;
    in
    mergeBySkillMaps label memberMaps;

  # Discover canonical per-skill `<dir>/<skill>/check-fragments.yaml` catalogs
  # inside a directory (e.g. `./linters`). Rejects legacy root
  # `<dir>/check-fragments.yaml` files and `default/check-fragments.yaml`
  # directories. Returns an attrset ready to pass as `checkFragments` to
  # `mkAllSkillsFlake` or `mkSkillRepoFlake`.
  discoverCheckFragments =
    dir:
    let
      hasRoot = builtins.pathExists (dir + "/check-fragments.yaml");
      entries = builtins.readDir dir;
      subdirs = builtins.attrNames (lib.filterAttrs (_: t: t == "directory") entries);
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
    assert lib.assertMsg (!hasRoot) (
      "discoverCheckFragments: legacy root check-fragments.yaml is unsupported; "
      + "place per-skill catalogs at <dir>/<skill>/check-fragments.yaml"
    );
    assert lib.assertMsg (!(perSkill ? default)) (
      "discoverCheckFragments: legacy default/check-fragments.yaml is unsupported; "
      + "name catalog subdirectories after skills"
    );
    perSkill;
in
{
  inherit
    isSource
    assertValidSource
    assertValidOrNull
    resolveEntry
    normalizeMap
    passthroughAttrs
    passthroughBySkillAttrs
    validateBySkillMap
    prefixBySkillMap
    mergeBySkillMaps
    collectFromMembers
    discoverCheckFragments
    ;
}
