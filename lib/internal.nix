{ nixpkgs }:
let
  inherit (nixpkgs) lib;
  constants = import ./constants.nix;

  # Single source of truth for the `systems` fan-out every builder needs
  # (packages/apps/devShells). `forAllSystems systems (system: …)` →
  # `{ <system> = …; }`.
  forAllSystems = systems: f: lib.genAttrs systems (system: f system);

  agentProfiles = import ./agent-profiles.nix;

  # Shared awk that normalizes installed SKILL.md frontmatter `name:`.
  # Used by both `mkSkill` (below) and `withNamePrefix`.
  normalizeFrontmatterScript = import ./normalize-frontmatter.nix;

  # Look up an agent profile by name; fail eval with the list of known
  # agents if the name isn't a known profile.
  resolveAgentProfile =
    agent:
    if agentProfiles ? ${agent} then
      agentProfiles.${agent}
    else
      throw (
        "${constants.name}: unknown agent profile ${builtins.toJSON agent}. "
        + "Known agents: "
        + lib.concatStringsSep ", " (builtins.attrNames agentProfiles)
        + ". Add a new profile to lib/agent-profiles.nix to extend this set."
      );

  # ── Shared validators ────────────────────────────────────────────────
  # Name/prefix rules live in lib/skill-name.nix (lib-only) so the
  # consumer-side `withNamePrefix` can share them; re-exported below.
  inherit (import ./skill-name.nix { inherit lib; })
    isValidSkillName
    assertValidSkillName
    validateNamePrefix
    validateNamespaceSegment
    assertUniqueSkillNames
    ;

  checkFragmentsLib = import ./check-fragments.nix { inherit lib; };

  # Category prefix on every per-skill package attribute key, before the
  # owner namespace segment and the skill name: `<packagePrefix><owner>-<name>`.
  # The single default every builder resolves against (they take
  # `packagePrefix ? null` and fall back here) so the convention lives in
  # one place. Aggregates/envs use the plural `agent-skills-` form.
  defaultPackagePrefix = "agent-skill-";

  # ── Sentinel ─────────────────────────────────────────────────────────
  # The `.agent-skills-nix-managed.json` record written into every installed
  # skill. Single source of truth for the schema/field set; `mkSkill`
  # builds it at eval and adds `contentHash` (see ./bash/content-hash.bash)
  # when it builds the skill, and `withNamePrefix` rewrites only
  # `skillName` and `contentHash` on an already-built file via jq (see
  # lib/with-name-prefix.nix) — keep the two in sync through this
  # definition.
  mkSentinel =
    {
      name,
      originalSkillName,
      version,
      provenance,
    }:
    builtins.toJSON {
      schemaVersion = 2;
      managedBy = provenance.upstreamUrl;
      managedByRev = provenance.rev;
      managedByDirty = provenance.dirty;
      managedByNarHash = provenance.narHash;
      skillName = name;
      inherit originalSkillName version;
    };

  # Filter an attrset's keys to those a skill package set exposes under
  # `prefix` — drops `default` / `<name>-all` aggregate keys. Used wherever
  # a source's `packages.<system>` is sifted for its per-skill entries.
  skillKeysWithPrefix =
    attrs: prefix: builtins.filter (lib.hasPrefix prefix) (builtins.attrNames attrs);

  # ── Rename-context plumbing ──────────────────────────────────────────
  # The rename formula (`renameFn`) is handed a context attrset, not a
  # bare string, so a derived name can encode where the skill came from
  # (owner/repo), which revision, and when it was last touched in git.

  # Nix flakes already expose `self.lastModifiedDate` as a UTC
  # "%Y%m%d%H%M%S" string, and nixpkgs' own lib/flake-version-info.nix
  # derives dates by slicing exactly that. So the date the rename
  # formula wants is a substring op, not epoch arithmetic — no
  # civil-from-days math, no IFD, no coreutils `date`.
  sliceNixDate =
    s:
    if s == null then
      {
        date = null;
        compact = null;
      }
    else
      let
        sub = builtins.substring;
      in
      {
        compact = sub 0 8 s; # "YYYYMMDD"
        date = "${sub 0 4 s}-${sub 4 2 s}-${sub 6 2 s}"; # "YYYY-MM-DD"
      };

  # Host-agnostic `owner` / `repo` extraction from any git URL shape:
  # `scheme://[user@]host[:port]/owner/repo[.git]`, scp-like
  # `git@host:owner/repo.git`, flake shorthand `type:owner/repo`, and
  # bare `owner/repo`. Returns nulls rather than throwing so a formula
  # that doesn't reference owner/repo still works for any source.
  #
  # `builtins.parseFlakeRef` is deliberately NOT used: it throws an
  # *uncatchable* eval error on scp-like URLs (`tryEval` does not
  # rescue it) and mis-types plain `https://` / bare-slug refs. There
  # is no host-agnostic owner/repo concept anyway (GitLab subgroups,
  # Gitea, self-hosted) so for >2 path segments this takes the last
  # two — best effort, documented as such.
  parseRepoSlug =
    url:
    let
      noGit = lib.removeSuffix ".git" (lib.removeSuffix "/" url);
      # Leading `<scheme>:` before any `/`, lowercased (github, gitlab,
      # git+ssh, git+file, file, path, https, …). null when there is none.
      schemeMatch = builtins.match "([a-zA-Z][a-zA-Z0-9+.-]*):.*" noGit;
      scheme = if schemeMatch == null then null else lib.toLower (builtins.head schemeMatch);
      # A `file`/`path` ref (incl. `git+file`), or a bare local filesystem
      # path / store path, has no hosting-owner concept — its "owner" must
      # resolve to null so `namespaceFn`'s default fails loud rather than
      # fabricating a segment from a directory name.
      isLocal =
        (scheme != null && (lib.hasInfix "file" scheme || scheme == "path"))
        || (scheme == null && (lib.hasPrefix "/" noGit || lib.hasPrefix "." noGit));
      path =
        if lib.hasInfix "://" noGit then
          # scheme://[user@]host[:port]/owner/repo → drop scheme,
          # optional userinfo, and the host[:port] segment.
          let
            afterScheme = lib.last (lib.splitString "://" noGit);
            afterUser = lib.last (lib.splitString "@" afterScheme);
          in
          lib.concatStringsSep "/" (lib.drop 1 (lib.splitString "/" afterUser))
        else if lib.hasInfix ":" noGit then
          # scp-like `git@host:owner/repo` or shorthand `type:owner/repo`
          lib.last (lib.splitString ":" noGit)
        else
          noGit;
      parts = builtins.filter (s: s != "") (lib.splitString "/" path);
      n = builtins.length parts;
    in
    if !isLocal && n >= 2 then
      {
        owner = builtins.elemAt parts (n - 2);
        repo = builtins.elemAt parts (n - 1);
      }
    else
      {
        owner = null;
        repo = null;
      };

  # Assemble the attrset passed to `renameFn`. `source` is the *skill's*
  # origin repo (the consumer fills it from their own flake `self` +
  # owner/repo); `toolingProvenance` is the agent-skills-nix lineage that
  # built the tooling (already threaded everywhere as `provenance`).
  # Kept distinct on purpose: in a marketplace flake the skills and the
  # build tooling routinely live in different repos.
  mkRenameContext =
    {
      name,
      source ? null,
      toolingProvenance,
    }:
    let
      tSlug = parseRepoSlug toolingProvenance.upstreamUrl;
      # `x or y`-the-keyword only works on attr selection, so a plain
      # null-coalescing helper for the "use source's value, else derive".
      orElse = x: y: if x == null then y else x;
      get = a: if source == null then null else (source.${a} or null);
      srcRevRaw = get "rev";
      srcDirty =
        if source == null then
          null
        else
          (source.dirty or (srcRevRaw != null && lib.hasSuffix "-dirty" srcRevRaw));
      srcRev = if srcRevRaw == null then null else lib.removeSuffix "-dirty" srcRevRaw;
      srcShort = if srcRev == null then null else orElse (get "shortRev") (builtins.substring 0 7 srcRev);
      srcSlug =
        if source == null then
          {
            owner = null;
            repo = null;
          }
        else if (source ? owner) || (source ? repo) then
          {
            owner = source.owner or null;
            repo = source.repo or null;
          }
        else if source ? url then
          parseRepoSlug source.url
        else
          {
            owner = null;
            repo = null;
          };
      srcLM = get "lastModified";
      lmd = sliceNixDate (get "lastModifiedDate");
    in
    {
      inherit name;
      source = {
        inherit (srcSlug) owner repo;
        url = orElse (get "url") (
          if srcSlug.owner != null && srcSlug.repo != null then
            "github:${srcSlug.owner}/${srcSlug.repo}"
          else
            null
        );
        rev = srcRev;
        shortRev = srcShort;
        dirty = srcDirty;
        narHash = get "narHash";
        lastModified = srcLM;
        lastModifiedDate = lmd.date;
        lastModifiedCompact = lmd.compact;
      };
      tooling = {
        inherit (tSlug) owner repo;
        url = toolingProvenance.upstreamUrl;
        rev = toolingProvenance.rev;
        shortRev = builtins.substring 0 7 toolingProvenance.rev;
        dirty = toolingProvenance.dirty;
        narHash = toolingProvenance.narHash;
      };
    };

  # Apply the rename formula to one skill. Returns the post-rename
  # `effective` name plus the `original` (pre-rename) name kept for the
  # sentinel's `originalSkillName`. Centralizes the `renameFn
  # (mkRenameContext {...})` call shared by the single- and multi-skill
  # builders so the context shape can't drift between them.
  applyRename =
    {
      name,
      source ? null,
      provenance,
      renameFn,
    }:
    {
      effective = renameFn (mkRenameContext {
        inherit name source;
        toolingProvenance = provenance;
      });
      original = name;
    };

  # Compose a package attribute key from the category prefix, the resolved
  # owner namespace segment, and the effective skill name. The single
  # source of truth for the `<packagePrefix><namespace>-<name>` key shape;
  # an empty namespace yields `<packagePrefix><name>`.
  mkPackageKey =
    {
      packagePrefix,
      namespace,
      name,
    }:
    if namespace == "" then "${packagePrefix}${name}" else "${packagePrefix}${namespace}-${name}";

  # Resolve the owner namespace segment for a package key from a
  # `namespaceFn` (default `ctx: ctx.source.owner`) and a rename context.
  # Fail loud, never invent a name: a null result (no/local/ownerless
  # source) throws and lists the three escapes; "" passes through as a
  # deliberate opt-out; a non-empty segment is validated.
  resolveNamespace =
    { namespaceFn, ctx }:
    let
      segment = namespaceFn ctx;
    in
    if segment == null then
      throw ''
        ${constants.name}: could not resolve a package-key namespace for skill ${builtins.toJSON ctx.name}.
        The namespace defaults to the source owner (`ctx.source.owner`), which is null here — the
        source is unset, local (file:/path:), or otherwise ownerless. Choose one:
          • pass `source` with a derivable owner, e.g. { url = "github:owner/repo"; } or { owner = "owner"; };
          • set `namespaceFn = _: "your-handle"` to name the package keys explicitly; or
          • set `namespaceFn = _: ""` to ship un-namespaced keys on purpose.
      ''
    else
      validateNamespaceSegment segment;

  # One-stop naming resolution for a single skill, shared by the single-
  # and multi-skill builders so the rename context, namespace resolution,
  # and key composition can't drift between them. Returns the effective
  # (installed) name, the pre-rename original, the resolved namespace, and
  # the package attribute key.
  resolveSkillNaming =
    {
      name,
      source ? null,
      provenance,
      renameFn,
      namespaceFn,
      packagePrefix,
    }:
    let
      ctx = mkRenameContext {
        inherit name source;
        toolingProvenance = provenance;
      };
      effective = renameFn ctx;
      namespace = resolveNamespace { inherit namespaceFn ctx; };
    in
    {
      inherit effective namespace;
      original = name;
      key = mkPackageKey {
        inherit packagePrefix namespace;
        name = effective;
      };
    };

  # Resolve the aggregate "all" bundle's attribute name from an explicit
  # override or the resolved owner namespace (`agent-skills-<namespace>-all`,
  # or `agent-skills-all` when the namespace is ""). Shared by
  # `mkAllSkillsFlake` and `mkSkillRepoFlake`.
  resolveAggregateName =
    {
      name ? null,
      namespaceFn,
      source ? null,
      provenance,
    }:
    let
      aggNamespace = resolveNamespace {
        inherit namespaceFn;
        ctx = mkRenameContext {
          name = "all";
          inherit source;
          toolingProvenance = provenance;
        };
      };
    in
    if name != null then
      name
    else if aggNamespace == "" then
      "agent-skills-all"
    else
      "agent-skills-${aggNamespace}-all";

  mkSkill =
    system:
    {
      name,
      src,
      version ? "0.1.0",
      # Human-facing Nix derivation `meta.description`, independent of
      # `SKILL.md` frontmatter `description` (which stays terse for agent
      # startup token budgets).
      description ? "Claude Code skill: ${name}",
      # Optional extended Nix derivation `meta.longDescription`, independent
      # of `SKILL.md` frontmatter. Omitted from `meta` when null.
      longDescription ? null,
      # Additional top-level directories to ship alongside the standard
      # SKILL.md / references / scripts / harness / model-tiers layout. Use for
      # upstream skills whose SKILL.md references content in non-standard
      # subdirs (e.g. anthropics/skills' skill-creator references `agents/`,
      # `assets/`, `eval-viewer/`). Each entry is a bare directory name
      # relative to the skill source root; missing dirs are silently ignored,
      # same as references/scripts/harness/model-tiers.
      extraDirs ? [ ],
      # Additional top-level files to ship at the install root. Each entry
      # is a shell glob evaluated in the skill source root at install time
      # (nullglob: no-match patterns are silently dropped, same posture as
      # `extraDirs`). Matches that resolve to directories are skipped — use
      # `extraDirs` for those. Use for upstream skills whose SKILL.md
      # cross-references loose flat files at the top level (e.g.
      # obra/superpowers' `visual-companion.md`, `code-reviewer.md`),
      # which the standard SKILL.md + references/ + scripts/ whitelist
      # would otherwise drop.
      extraFiles ? [ ],
      # The skill's identity *before* any rename — the directory name as
      # discovered (multi-skill) or the caller's `skillName` (single).
      # Recorded in the sentinel as provenance so a remapped install can
      # still be traced back to what it was called upstream. Defaults to
      # `name` (no rename).
      originalSkillName ? name,
      # Packages whose `bin/` the skill's scripts need at run time, such
      # as `[ pkgs.babashka ]`. When non-empty, each executable file
      # directly in `scripts/` is wrapped with `makeWrapper --prefix PATH`,
      # so it finds them without the user installing them. The wrapper
      # keeps the script's name; the original moves beside it as
      # `.<name>-wrapped`. Only the Nix-built install is wrapped: a copy of
      # the source tree runs the scripts against the user's own PATH.
      scriptInputs ? [ ],
      # Optional `check-fragments.yaml` catalog (path, derivation, non-empty
      # string, or path-like attrset) attached to `passthru.checkFragments`
      # for direct consumption by `norma.catalogs`. Omitted when null.
      checkFragments ? null,
      # Provenance from lib/default.nix: which agent-skills-nix lineage built
      # this, what rev / dirty state, and the source narHash for
      # differentiation across dirty builds. Written verbatim into the
      # `.agent-skills-nix-managed.json` sentinel so reconcile/reap can decide
      # what's "ours" without needing flake metadata at runtime.
      provenance,
    }:
    let
      pkgs = nixpkgs.legacyPackages.${system};

      # See lib/normalize-frontmatter.nix for the rename contract; the
      # script is shared with `withNamePrefix` so both rewrite frontmatter
      # `name:` identically. Run by ./bash/mk-skill-install-phase.bash via
      # `awk -v newname=… -f`.
      normalizeFrontmatterAwk = pkgs.writeText "normalize-skill-frontmatter.awk" normalizeFrontmatterScript;

      sentinel = mkSentinel {
        inherit
          name
          originalSkillName
          version
          provenance
          ;
      };

      # extraFiles and extraDirs are the caller's own strings, which may
      # hold `@`, so they reach the script as derivation attributes
      # rather than through replaceVars, whose substitution and leftover
      # check would read an `@…@` in them as a placeholder.
      installPhaseScript = pkgs.replaceVars ./bash/mk-skill-install-phase.bash {
        name = lib.escapeShellArg name;
        normalizeFrontmatterAwk = lib.escapeShellArg normalizeFrontmatterAwk;
        scriptInputsPath = lib.escapeShellArg (lib.makeBinPath scriptInputs);
        scriptInputsNames = lib.escapeShellArg (lib.concatMapStringsSep " " lib.getName scriptInputs);
        contentHashBash = lib.escapeShellArg "${./bash/content-hash.bash}";
        sentinelFile = lib.escapeShellArg constants.sentinelFile;
        legacySentinelFile = lib.escapeShellArg constants.legacySentinelFile;
      };
    in
    assert assertValidSkillName name "skill name";
    assert checkFragmentsLib.assertValidOrNull "mkSkill '${name}'" checkFragments;
    pkgs.stdenvNoCC.mkDerivation {
      pname = "agent-skill-${name}";
      inherit version src;
      dontBuild = true;
      nativeBuildInputs = [ pkgs.jq ] ++ lib.optional (scriptInputs != [ ]) pkgs.makeWrapper;
      # Pass the JSON via env so we don't have to escape it inside the bash
      # heredoc; bash will see it as a single literal string.
      passAsFile = [ "sentinel" ];
      inherit sentinel;
      # Discovery markers consumed by darwinModules.default: lets the
      # activation hook filter `environment.systemPackages` for skills and
      # extract the bare skill name without parsing `pname`. When provided,
      # `passthru.checkFragments` exposes the skill's check-fragments catalog
      # directly to `norma.catalogs`.
      passthru = {
        isFlakeSkill = true;
        flakeSkillName = name;
      }
      // checkFragmentsLib.passthroughAttrs checkFragments;
      # Each a space-separated list of `lib.escapeShellArg` words.
      extraFilesArgs = lib.concatMapStringsSep " " lib.escapeShellArg extraFiles;
      extraDirsArgs = lib.concatMapStringsSep " " lib.escapeShellArg extraDirs;
      # The install script lives in its own file; see it for each value.
      installPhase = "source ${installPhaseScript}\n";
      meta =
        with pkgs.lib;
        {
          inherit description;
          license = licenses.asl20;
          platforms = platforms.unix;
        }
        // optionalAttrs (longDescription != null) {
          inherit longDescription;
        };
    };

  # A subdirectory of `skillsDir` is a "skill" iff it contains a SKILL.md.
  # Returns a sorted list of { name; src; } records.
  # Recursively find skills under `skillsDir`. A directory containing a
  # SKILL.md is a skill and a leaf — its own references/ scripts/ subdirs
  # are not re-scanned; any other directory is a grouping folder whose
  # children are scanned. This lets skills be organized into subdirectories
  # (e.g. skills/<group>/<skill>/) without the group dirs being mistaken for
  # skills or a skill's internal subdirs spawning phantom skills. A skill's
  # `name` is its own directory's basename, independent of any enclosing
  # group, so the on-disk grouping never leaks into skill identity or
  # package keys. A flat skills/<skill>/ layout still works (it is just the
  # depth-1 case), so this is backward compatible.
  discoverSkills =
    skillsDir:
    let
      go =
        dir:
        if builtins.pathExists (dir + "/SKILL.md") then
          [
            {
              # Discard string context: when `skillsDir` is a store-path string
              # (e.g. a flake input passed as `"${src}"`), `baseNameOf` carries
              # that context into the name, which then throws when used as an
              # attribute key (groupBy in assertUniqueSkillNames, package keys).
              # The name is a logical identifier, so the context is never wanted.
              name = builtins.unsafeDiscardStringContext (baseNameOf dir);
              src = dir;
            }
          ]
        else
          let
            entries = builtins.readDir dir;
            subdirs = builtins.attrNames (lib.filterAttrs (_: t: t == "directory") entries);
          in
          lib.concatMap (n: go (dir + "/${n}")) subdirs;
    in
    go skillsDir;

  # Bash-array body: one `"name:store_path"` line per skill, indented.
  skillsArrayBody =
    skills:
    if skills == [ ] then "" else lib.concatMapStringsSep "\n" (s: ''"${s.name}:${s.drv}"'') skills;

  # Shared prelude, ./bash/scope-prelude.bash: sets `app_name`,
  # `personal_suffix`, `project_suffix` and sources scope.bash so
  # `parse_scope_args` is available to the per-app bash that follows.
  scopePrelude =
    pkgs:
    { appName, profile }:
    let
      constantsBash = pkgs.writeText "constants.bash" constants.shellVars;
    in
    "source ${
      pkgs.replaceVars ./bash/scope-prelude.bash {
        inherit appName;
        inherit (profile) personalSuffix projectSuffix;
        constantsBash = "${constantsBash}";
        scopeBash = "${./bash/scope.bash}";
      }
    }\n";

  # Factory behind every installer/reap/purge/reconcile/uninstall/preview app.
  # The `<verb>` apps share one shape — `writeShellApplication` whose
  # `text` is `scopePrelude` + a few env-var assignments + sourced helper
  # libraries + an optional `skills_list` array + the verb's bash script.
  # Only four things vary per verb, all passed in: `runtimeInputs`, the
  # extra env-var lines (`extraEnv`), which `./bash/*.bash` helpers get
  # sourced (`sourceModules`), and whether a `skills_list` array is emitted
  # (`skills` non-null). The base `excludeShellChecks` are shared; an app
  # that defines a var consumed only by a sourced helper adds `SC2034`.
  mkShellApp =
    system:
    {
      verb,
      appName,
      profile,
      runtimeInputs,
      extraEnv ? "",
      sourceModules ? [ ],
      skills ? null,
      extraExcludeShellChecks ? [ ],
    }:
    let
      pkgs = nixpkgs.legacyPackages.${system};
      fullAppName = "${verb}-${appName}";
      sourceLines =
        if sourceModules == [ ] then
          ""
        else
          lib.concatMapStringsSep "\n" (m: "source ${m}") sourceModules + "\n";
      skillsArray =
        if skills == null then "" else "declare -a skills_list=(\n${skillsArrayBody skills}\n)\n";
    in
    pkgs.writeShellApplication {
      name = fullAppName;
      inherit runtimeInputs;
      # shellcheck can't follow `source <store-path>` because the helper
      # libraries aren't declared as inputs in the bash sense.
      excludeShellChecks = [
        "SC1091" # source <store-path> not followable
        "SC2154"
        # vars (target_root, gcroots_dir, scope_remaining_args)
        # are assigned by scope.bash, which shellcheck can't follow
        "SC2016"
        # `nn` inside single-quoted printf strings is literal
        # backtick markup, not an attempt to expand a subshell
      ]
      ++ extraExcludeShellChecks;
      # scopePrelude ends with a trailing newline; each piece below is
      # newline-terminated (or empty) so no two tokens glue together.
      text =
        scopePrelude pkgs {
          appName = fullAppName;
          inherit profile;
        }
        + extraEnv
        + "\n"
        + sourceLines
        + skillsArray
        + builtins.readFile ./bash/${verb}.sh;
    };

  # Install and reconcile write the project-scope layout (see
  # ./bash/project-layout.bash); they and uninstall, reap and purge rewrite
  # its exclude block. All five carry the profile's optional `projectLink`
  # and source the layout helper.
  projectLinkEnv = profile: "project_link='${profile.projectLink or ""}'";

  # Bash-array declaration for `former_upstream_urls`, emitted beside
  # `upstream_url` in every verb that reads `managedBy` via `ownership.bash`.
  formerUpstreamUrlsEnv =
    provenance:
    let
      urls = if provenance == null then [ ] else (provenance.formerUpstreamUrls or [ ]);
    in
    "declare -a former_upstream_urls=(${lib.concatMapStringsSep " " lib.escapeShellArg urls})";
  projectScopeModules = [
    ./bash/ownership.bash
    ./bash/lock.bash
    ./bash/project-layout.bash
  ];

  # Reconcile at project scope also compares each declared skill with the
  # personal scope's copy (./bash/personal-scope.bash), and names the agent
  # in what it reports.
  reconcileModules = projectScopeModules ++ [
    ./bash/content-hash.bash
    ./bash/personal-scope.bash
  ];
  agentEnv = profile: ''
    agent_display_name='${profile.displayName or "The agent"}'
    personal_takes_precedence='${if profile.personalTakesPrecedence or false then "1" else ""}'
  '';

  # Lineage-keyed sweep for `reap` (used by home-manager-module.nix).
  # Removes only garbage-collected (broken) entries this lineage owns.
  mkReap =
    system:
    {
      appName,
      provenance,
      profile,
    }:
    mkShellApp system {
      verb = "reap";
      inherit appName profile;
      runtimeInputs = with nixpkgs.legacyPackages.${system}; [
        coreutils
        findutils
        flock
        git
        jq
      ];
      extraEnv = ''
        upstream_url='${provenance.upstreamUrl}'
        ${formerUpstreamUrlsEnv provenance}
        ${projectLinkEnv profile}
      '';
      sourceModules = projectScopeModules ++ [ ./bash/lineage-sweep.bash ];
      extraExcludeShellChecks = [ "SC2034" ];
    };

  mkReconcile =
    system:
    {
      appName,
      skills,
      provenance,
      profile,
      # `{ <skill> = <text or path>; }`: each becomes a read-only
      # `<skill>.preferences.md` beside the installed skills, linked from
      # the store, where a skill's "Your preferences" section reads it.
      preferences ? { },
      # The command a project reconcile names for updating the project's
      # skills when one differs from the personal scope's copy; null names
      # `nix flake update --flake <project-root>`. The
      # AGENT_SKILLS_NIX_PROJECT_UPDATE_COMMAND variable overrides it.
      projectUpdateCommand ? null,
    }:
    let
      pkgs = nixpkgs.legacyPackages.${system};
      preferenceFiles = lib.mapAttrsToList (
        skill: value:
        let
          file = "${skill}.preferences.md";
        in
        {
          inherit file;
          drv = pkgs.writeText file (if builtins.isString value then value else builtins.readFile value);
        }
      ) preferences;
      preferencesArray =
        "declare -a preferences_list=(\n"
        + lib.concatMapStringsSep "\n" (p: ''"${p.file}:${p.drv}"'') preferenceFiles
        + "\n)\n";
    in
    mkShellApp system {
      verb = "reconcile";
      inherit appName profile skills;
      runtimeInputs =
        (with pkgs; [
          coreutils
          findutils
          flock
          git
          gnugrep
          jq
        ])
        ++ [
          ((import ./skill-preferences.nix).mkProgram { inherit pkgs; })
        ];
      extraEnv = ''
        upstream_url='${provenance.upstreamUrl}'
        ${formerUpstreamUrlsEnv provenance}
        owner_app='${appName}'
        ${projectLinkEnv profile}
        default_project_update_command=${
          lib.escapeShellArg (if projectUpdateCommand == null then "" else projectUpdateCommand)
        }
      ''
      + agentEnv profile
      + preferencesArray;
      sourceModules = reconcileModules;
      # project_link and the agent's names are consumed only by the
      # sourced modules.
      extraExcludeShellChecks = [ "SC2034" ];
    };

in
{
  inherit
    forAllSystems
    mkSkill
    mkRenameContext
    applyRename
    resolveSkillNaming
    resolveNamespace
    resolveAggregateName
    mkPackageKey
    assertUniqueSkillNames
    defaultPackagePrefix
    discoverSkills
    mkReap
    mkReconcile
    resolveAgentProfile
    agentProfiles
    skillKeysWithPrefix
    validateNamePrefix
    validateNamespaceSegment
    assertValidSkillName
    isValidSkillName
    ;
}
