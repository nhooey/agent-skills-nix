# Pure-nixpkgs skill repository flake builder (`lib.mkSkillRepoFlake`).
#
# Lets a pure skill repository stay ~16 lines with only `nixpkgs` and
# `agent-skills-nix` in its `flake.lock` (no `flake-parts`, `systems`,
# `devshell`, or `treefmt-nix` required), while providing:
#   - Standard per-skill `packages.<system>.*`, aggregate (`name`), `default`,
#     and `bySkillName.<system>.*` outputs compatible with `agent-skills-nixpkgs`.
#   - Preview and install `apps.<system>.*` (`default`, `preview`, `install`).
#   - Opt-in pure-nixpkgs `formatter.<system>` (defaulting to `nixfmt`) and
#     offline `checks.<system>.formatting`.
#   - Four default pure-nixpkgs mechanical checks (`skill-shipped-links`,
#     `skill-budget`, `skill-scripts`, `skill-public-leak`) plus package builds,
#     optional `.agents/skills.yaml` schema validation, and opt-in
#     `skill-checks.nix` (`skill-layout`, `skill-description`, `skill-lint`).
#   - Lightweight pure-nixpkgs `devShells.<system>.default` with non-fatal
#     non-HM onboarding hint (`lib.devShellSkillsHint`).
#   - Optional `devFlake` isolation slot for authoring-only inputs (such as
#     citation synthesis and witness flakes) without polluting root `flake.lock`.
#   - `checkFragments` output contract (defaulting cleanly to `{}`) propagated
#     onto packaged skill and aggregate derivations as `passthru.checkFragments`.
{
  nixpkgs,
  # Consumer's flake `self` (used as default repository root and source
  # provenance metadata when present).
  self ? null,
  # Optional explicit repository root path override (defaults to `self`).
  src ? null,
  # Path to the directory holding skill folders (defaults to `${root}/skills`).
  skillsDir ? null,
  # Shorthand repository owner string (e.g. `"nhooey"`), merged into `source`
  # so pure skill repositories need no separate `source.nix`.
  owner ? null,
  # Optional full origin source attrset (merged with `owner` and `self`).
  source ? null,
  # Aggregate package attribute key (defaults via `mkAllSkillsFlake` to
  # `agent-skills-<owner>-all` or `agent-skills-all`).
  name ? null,
  # Systems to fan out over (defaults to `agent-skills-nix`'s `defaultSystems`).
  systems ? defaultSystems,
  # Agent profile name for `apps.<system>.install` (default `"claude-code"`).
  agent ? "claude-code",
  # Category prefix on per-skill package keys (default `"agent-skill-"`).
  packagePrefix ? null,
  # Owner namespace formula for package keys (default `ctx: ctx.source.owner`).
  namespaceFn ? (ctx: ctx.source.owner),
  # Per-skill rename formula (default identity).
  renameFn ? (ctx: ctx.name),
  extraDirs ? [ ],
  extraFiles ? [ ],
  scriptInputs ? { },
  descriptions ? { },
  longDescriptions ? { },
  # Pure-nixpkgs formatting configuration:
  # - attrset `{ enable ? true; check ? true; nixfmt ? true; yamlfmt ? false;
  #              shfmt ? false; excludes ? [...]; }`
  # - `false` or `null` to omit `formatter` and the formatting check
  # - function `pkgs: <formatter-drv>` for a custom formatter derivation
  formatter ? { },
  # Preview/install apps configuration (`false` / `null` or `{ enable ? true; }`).
  apps ? { },
  # Mechanical and packaging checks configuration (`false` / `null` or attrset):
  #   packages ? true
  #   shippedLinks ? { enable ? true; ignorePatterns ? [ ]; }
  #   skillBudget ? { enable ? true; maxLines ? 500; maxTokens ? 5000;
  #                   bytesPerToken ? 4; startupBudget ? 20000;
  #                   mcpReserve ? 8000; startupCeiling ? null; }
  #   shippedScripts ? { enable ? true; shellcheckSeverity ? "style";
  #                      checkShfmt ? false; ruffConfig ? null; }
  #   publicLeak ? { enable ? true; checkHomePaths ? true; forbiddenTerms ? [ ];
  #                  allowedHomeNames ? [ "Shared" ]; allowPatterns ? [ ]; }
  #   skillsManifest ? { enable ? true; }
  #   skillChecks ? { enable ? false; }
  #   extra ? (_: { })
  checks ? { },
  # Lightweight pure-nixpkgs devShell (`false` / `null` or attrset):
  #   enable ? true
  #   packages ? (_pkgs: [ ])
  #   shellHook ? ""
  #   skillsHint ? true
  devShell ? { },
  # Optional authoring-only dev flake isolation slot (evaluated flake attrset
  # or function `{ nixpkgs, systems, packages, bySkillName }: { ... }`).
  devFlake ? null,
  # Check-fragments catalog configuration (default `{}`), attached to
  # packaged skill and aggregate derivations via `passthru.checkFragments`
  # for direct consumption by `norma.catalogs`. Accepts `null`, `{ }`, a
  # single catalog source/function (bound as `default` for the aggregate),
  # or an attrset mapping discovered skill names (and optional `default`) to
  # catalog sources (e.g. `lib.discoverCheckFragments ./linters`).
  checkFragments ? { },
  # Injected by lib/default.nix.
  provenance,
  defaultSystems,
}:
let
  inherit (nixpkgs) lib;
  internal = import ./internal.nix { inherit nixpkgs; };
  checkFragmentsLib = import ./check-fragments.nix { inherit lib; };
  mkSkillsEnv = import ./mk-skills-env.nix { };
  skillBudgetLib = import ./skill-budget.nix;
  skillsManifestLib = import ./skills-manifest-schema.nix;
  devShellSkillsHint = builtins.readFile ./bash/devshell-skills-hint.sh;

  forAllSystems = internal.forAllSystems systems;

  repoRoot = if src != null then src else self;
  rootPath =
    if repoRoot == null then
      null
    else if builtins.isAttrs repoRoot then
      repoRoot.outPath
    else
      repoRoot;

  resolvedSkillsDir =
    if skillsDir != null then
      skillsDir
    else if rootPath != null then
      rootPath + "/skills"
    else
      throw "mkSkillRepoFlake: pass `self`, `src`, or `skillsDir` so skills can be discovered.";

  selfMeta =
    if self != null && builtins.isAttrs self then
      lib.optionalAttrs (self ? rev || self ? dirtyRev) {
        rev = self.rev or self.dirtyRev;
      }
      // lib.optionalAttrs (self ? lastModified) {
        inherit (self) lastModified;
      }
      // lib.optionalAttrs (self ? lastModifiedDate) {
        inherit (self) lastModifiedDate;
      }
      // lib.optionalAttrs (self ? narHash) {
        inherit (self) narHash;
      }
    else
      { };

  mergedSourceAttrs =
    selfMeta
    // lib.optionalAttrs (owner != null) { inherit owner; }
    // (if source != null then source else { });

  resolvedSource = if mergedSourceAttrs == { } then null else mergedSourceAttrs;

  base = import ./mk-all-skills-flake.nix {
    inherit
      nixpkgs
      systems
      name
      agent
      packagePrefix
      namespaceFn
      renameFn
      extraDirs
      extraFiles
      scriptInputs
      descriptions
      longDescriptions
      checkFragments
      provenance
      defaultSystems
      ;
    skillsDir = resolvedSkillsDir;
    source = resolvedSource;
  };

  # Resolve the aggregate bundle name matching `mkAllSkillsFlake`.
  aggName = internal.resolveAggregateName {
    inherit
      name
      namespaceFn
      provenance
      ;
    source = resolvedSource;
  };

  # ── Normalize toggleable option blocks ────────────────────────────────
  normalizeBlock =
    defaults: input:
    if input == false || input == null then
      defaults // { enable = false; }
    else if input == true then
      defaults // { enable = true; }
    else
      defaults // input;

  fmtIsFn = builtins.isFunction formatter;
  fmtCfg =
    if fmtIsFn then
      {
        enable = true;
        check = false;
        nixfmt = false;
        yamlfmt = false;
        shfmt = false;
        excludes = [ ];
      }
    else
      normalizeBlock {
        enable = true;
        check = true;
        nixfmt = true;
        yamlfmt = false;
        shfmt = false;
        excludes = [
          ".agents"
          ".claude"
          ".git"
          "result"
        ];
      } formatter;

  appsCfg = normalizeBlock {
    enable = true;
  } apps;

  checksEnabled = !(checks == false || checks == null);
  checksRaw = if builtins.isAttrs checks then checks else { };

  checkPackages = checksEnabled && (checksRaw.packages or true);
  shippedLinksCfg = normalizeBlock {
    enable = checksEnabled;
    ignorePatterns = [ ];
  } (if checksEnabled then (checksRaw.shippedLinks or { }) else false);
  skillBudgetCfg = normalizeBlock {
    enable = checksEnabled;
    maxLines = 500;
    maxTokens = 5000;
    bytesPerToken = 4;
    startupBudget = 20000;
    mcpReserve = 8000;
    startupCeiling = null;
  } (if checksEnabled then (checksRaw.skillBudget or { }) else false);
  shippedScriptsCfg = normalizeBlock {
    enable = checksEnabled;
    shellcheckSeverity = "style";
    checkShfmt = false;
    ruffConfig = null;
  } (if checksEnabled then (checksRaw.shippedScripts or { }) else false);
  publicLeakCfg = normalizeBlock {
    enable = checksEnabled;
    checkHomePaths = true;
    forbiddenTerms = [ ];
    allowedHomeNames = [ "Shared" ];
    allowPatterns = [ ];
  } (if checksEnabled then (checksRaw.publicLeak or { }) else false);
  skillsManifestCfg = normalizeBlock {
    enable = checksEnabled;
  } (if checksEnabled then (checksRaw.skillsManifest or { }) else false);
  skillChecksCfg = normalizeBlock {
    enable = false;
  } (if checksEnabled then (checksRaw.skillChecks or { }) else false);
  extraChecksFn = if checksEnabled then (checksRaw.extra or (_: { })) else (_: { });

  devShellCfg = normalizeBlock {
    enable = true;
    packages = _pkgs: [ ];
    shellHook = "";
    skillsHint = true;
  } devShell;

  # ── Pure-nixpkgs formatter builder ────────────────────────────────────
  formatterRuntimeTools =
    pkgs:
    lib.optional fmtCfg.nixfmt pkgs.nixfmt
    ++ lib.optional fmtCfg.yamlfmt pkgs.yamlfmt
    ++ lib.optional fmtCfg.shfmt pkgs.shfmt;

  mkFormatterFor =
    system:
    let
      pkgs = nixpkgs.legacyPackages.${system};
      configJson = pkgs.writeText "skill-repo-fmt-config.json" (
        builtins.toJSON {
          inherit (fmtCfg)
            nixfmt
            yamlfmt
            shfmt
            excludes
            ;
        }
      );
    in
    if fmtIsFn then
      formatter pkgs
    else
      pkgs.writeShellApplication {
        name = "skill-repo-fmt";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.git
          pkgs.jq
        ]
        ++ formatterRuntimeTools pkgs;
        runtimeEnv = {
          SKILL_REPO_FMT_CONFIG = "${configJson}";
        };
        meta = {
          description = "Format repository files with pure-nixpkgs formatters.";
          mainProgram = "skill-repo-fmt";
        };
        text = builtins.readFile ./bash/skill-repo-fmt.sh;
      };

  # ── Preview & install apps ────────────────────────────────────────────
  mkAppsFor =
    system:
    let
      pkgs = nixpkgs.legacyPackages.${system};
      aggPkg = base.packages.${system}.default;
      profile = internal.resolveAgentProfile agent;
      skillRecords = lib.mapAttrsToList (skillName: drv: {
        name = skillName;
        inherit drv;
      }) base.bySkillName.${system};

      previewBin = pkgs.writeShellApplication {
        name = "preview-${aggName}";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.jq
          pkgs.yq-go
        ];
        runtimeEnv = {
          SKILLS_ENV = "${aggPkg}";
          REPO_AGG_NAME = aggName;
        };
        meta = {
          description = "Preview packaged skills in ${aggName}.";
          mainProgram = "preview-${aggName}";
        };
        text = builtins.readFile ./bash/skill-repo-preview.sh;
      };

      installBin = internal.mkReconcile system {
        appName = aggName;
        skills = skillRecords;
        inherit provenance profile;
      };

      previewApp = {
        type = "app";
        program = "${previewBin}/bin/preview-${aggName}";
        meta.description = previewBin.meta.description;
      };
      installApp = {
        type = "app";
        program = "${installBin}/bin/reconcile-${aggName}";
        meta.description = "Install and reconcile skills from ${aggName} (--scope=personal|project|custom).";
      };
    in
    {
      default = previewApp;
      preview = previewApp;
      install = installApp;
    };

  # ── Pure-nixpkgs mechanical & packaging checks ────────────────────────
  manifestPath = if rootPath != null then rootPath + "/.agents/skills.yaml" else null;
  hasManifest = manifestPath != null && builtins.pathExists manifestPath;

  mkChecksFor =
    system:
    let
      pkgs = nixpkgs.legacyPackages.${system};
      resolved = resolvedBaseFor system;
      aggPkg = resolved.packages.default;
      skillChecksLib = import ./skill-checks.nix { inherit pkgs; };

      pkgChecks = lib.optionalAttrs checkPackages resolved.packages;

      shippedLinksCheck = lib.optionalAttrs shippedLinksCfg.enable {
        skill-shipped-links = skillChecksLib.mkShippedLinksCheck {
          skills = aggPkg;
          inherit (shippedLinksCfg) ignorePatterns;
        };
      };

      skillBudgetCheck = lib.optionalAttrs skillBudgetCfg.enable {
        skill-budget = skillBudgetLib.mkBudgetCheck {
          inherit pkgs;
          name = "skill-budget";
          skills = aggPkg;
          budget = skillBudgetCfg.startupBudget;
          inherit (skillBudgetCfg) mcpReserve bytesPerToken;
          ceiling = skillBudgetCfg.startupCeiling;
          maxSkillLines = skillBudgetCfg.maxLines;
          maxSkillTokens = skillBudgetCfg.maxTokens;
        };
      };

      shippedScriptsCheck = lib.optionalAttrs shippedScriptsCfg.enable {
        skill-scripts = skillChecksLib.mkShippedScriptsCheck {
          skills = resolvedSkillsDir;
          inherit (shippedScriptsCfg)
            shellcheckSeverity
            checkShfmt
            ruffConfig
            ;
        };
      };

      publicLeakCheck = lib.optionalAttrs publicLeakCfg.enable {
        skill-public-leak = skillChecksLib.mkPublicLeakCheck {
          paths = aggPkg;
          inherit (publicLeakCfg)
            checkHomePaths
            forbiddenTerms
            allowedHomeNames
            allowPatterns
            ;
        };
      };

      formattingCheck = lib.optionalAttrs (fmtCfg.enable && fmtCfg.check && rootPath != null) {
        formatting = pkgs.runCommand "skill-repo-formatting-check" { } ''
          ${lib.getExe (mkFormatterFor system)} --check ${lib.escapeShellArg "${rootPath}"}
          touch "$out"
        '';
      };

      manifestCheck = lib.optionalAttrs (skillsManifestCfg.enable && hasManifest) {
        skills-manifest-schema = skillsManifestLib.mkSkillsManifestCheck {
          inherit pkgs;
          manifestFile = manifestPath;
        };
      };

      legacySkillChecks = lib.optionalAttrs (skillChecksCfg.enable && rootPath != null) (
        (skillChecksLib.forRepository rootPath).checks
      );

      extraChecks = extraChecksFn {
        inherit pkgs system;
        inherit (resolved) packages bySkillName;
      };
    in
    pkgChecks
    // legacySkillChecks
    // shippedLinksCheck
    // skillBudgetCheck
    // shippedScriptsCheck
    // publicLeakCheck
    // formattingCheck
    // manifestCheck
    // extraChecks;

  # ── Pure-nixpkgs devShell ─────────────────────────────────────────────
  mkDevShellFor =
    system:
    let
      pkgs = nixpkgs.legacyPackages.${system};
      hookParts =
        lib.optional devShellCfg.skillsHint devShellSkillsHint
        ++ lib.optional (devShellCfg.shellHook != "") devShellCfg.shellHook;
    in
    {
      default = pkgs.mkShellNoCC {
        packages =
          (lib.optionals fmtCfg.enable (formatterRuntimeTools pkgs)) ++ (devShellCfg.packages pkgs);
        shellHook = lib.concatStringsSep "\n" hookParts;
      };
    };

  # ── Optional devFlake isolation merge ─────────────────────────────────
  devOut =
    if devFlake == null then
      { }
    else if builtins.isFunction devFlake then
      devFlake {
        inherit nixpkgs systems;
        inherit (base) packages bySkillName;
      }
    else
      devFlake;

  repoCheckFragments = checkFragmentsLib.normalizeMap "mkSkillRepoFlake" checkFragments;
  devCheckFragments = checkFragmentsLib.normalizeMap "mkSkillRepoFlake devFlake" (
    devOut.checkFragments or null
  );
  devOnlyCheckFragments = builtins.removeAttrs devCheckFragments (
    builtins.attrNames repoCheckFragments
  );
  mergedCheckFragments = lib.filterAttrs (_: v: v != null) (devCheckFragments // repoCheckFragments);

  # Propagate any `devFlake`-supplied checkFragments entries (for `default` or
  # individual skills not overridden by root `checkFragments`) onto the
  # exported derivations without creating a cycle when `devFlake` is a
  # function over `base.{packages, bySkillName}`.
  resolvedBaseFor =
    system:
    if devOnlyCheckFragments == { } then
      {
        packages = base.packages.${system};
        bySkillName = base.bySkillName.${system};
      }
    else
      let
        pkgs = nixpkgs.legacyPackages.${system};
        updatedBySkillName = lib.mapAttrs (
          skillName: drv:
          if devOnlyCheckFragments ? ${skillName} then
            let
              resolved = checkFragmentsLib.resolveEntry "mkSkillRepoFlake devFlake (${skillName})" pkgs (
                devOnlyCheckFragments.${skillName}
              );
            in
            if resolved == null then
              drv
            else
              drv.overrideAttrs (old: {
                passthru = (old.passthru or { }) // checkFragmentsLib.passthroughAttrs resolved;
              })
          else
            drv
        ) base.bySkillName.${system};

        repoDefaultCf = checkFragmentsLib.resolveEntry "mkSkillRepoFlake (${aggName})" pkgs (
          repoCheckFragments.default or null
        );
        devDefaultCf = checkFragmentsLib.resolveEntry "mkSkillRepoFlake devFlake (${aggName})" pkgs (
          devOnlyCheckFragments.default or null
        );
        aggDrv = mkSkillsEnv {
          inherit pkgs;
          name = aggName;
          skills = map (
            m: updatedBySkillName.${m.name}
          ) base.packages.${system}.default.passthru.flakeSkillsEnv;
          checkFragments = if repoDefaultCf != null then repoDefaultCf else devDefaultCf;
        };

        updatedPackages = lib.mapAttrs (
          k: drv:
          if k == "default" || k == aggName then
            aggDrv
          else if drv.passthru.isFlakeSkill or false then
            updatedBySkillName.${drv.passthru.flakeSkillName}
          else
            drv
        ) base.packages.${system};
      in
      {
        packages = updatedPackages;
        bySkillName = updatedBySkillName;
      };

  hasFormatter = fmtCfg.enable || (devOut ? formatter);
  hasApps = appsCfg.enable || (devOut ? apps);
  hasChecks = checksEnabled || (devOut ? checks);
  hasDevShells = devShellCfg.enable || (devOut ? devShells);
in
{
  packages = forAllSystems (
    system: (resolvedBaseFor system).packages // (devOut.packages.${system} or { })
  );

  bySkillName = forAllSystems (system: (resolvedBaseFor system).bySkillName);

  checkFragments = mergedCheckFragments;
}
// lib.optionalAttrs hasApps {
  apps = forAllSystems (
    system: (lib.optionalAttrs appsCfg.enable (mkAppsFor system)) // (devOut.apps.${system} or { })
  );
}
// lib.optionalAttrs hasFormatter {
  formatter = forAllSystems (
    system:
    if devOut ? formatter && devOut.formatter ? ${system} then
      devOut.formatter.${system}
    else
      mkFormatterFor system
  );
}
// lib.optionalAttrs hasChecks {
  checks = forAllSystems (
    system: (lib.optionalAttrs checksEnabled (mkChecksFor system)) // (devOut.checks.${system} or { })
  );
}
// lib.optionalAttrs hasDevShells {
  devShells = forAllSystems (
    system:
    (lib.optionalAttrs devShellCfg.enable (mkDevShellFor system)) // (devOut.devShells.${system} or { })
  );
}
