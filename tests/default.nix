# Flake checks. Lifted out of flake.nix so the top-level outputs stay
# structural. Called once per system from dev/flake-module.nix.
{
  self,
  nixpkgs,
  system,
  flakeChecks,
}:
let
  pkgs = nixpkgs.legacyPackages.${system};
  lib = nixpkgs.lib;

  # Test fixtures (skill flakes built from tests/fixtures/examples/example-*
  # via the real builders). Imported here rather than threaded through
  # flake.nix so the top-level outputs stay structural.
  inherit
    (import ./fixtures.nix {
      flakeLib = self.lib;
      inherit nixpkgs;
    })
    fixture
    fixtureAll
    fixtureAllOwner
    fixtureRename
    fixtureAllRenamed
    fixtureExtraFiles
    fixtureExtraFilesOff
    fixtureExtraFilesNoMatch
    fixtureExtraFilesDirSkip
    fixtureScriptInputs
    fixtureAllScriptInputs
    fixtureAggCherryPick
    fixtureAggCherryPickPrefixed
    fixtureAggExclude
    fixtureAggExcludePrefixed
    fixtureAggExcludeOverlapSkills
    fixtureCombinationExclude
    fixtureCombinationReusedExclude
    fixtureCombinationExcludeOverlap
    fixtureAggExcludeUnknownSource
    fixtureAggExcludeNotInAllowlist
    fixtureCombinationExcludeUnknown
    fixtureAggExcludeAmbiguousBare
    fixtureAggExcludeByKey
    fixtureAggAmbiguousBare
    fixtureAggKeySelect
    fixtureAggKeySelectTypo
    fixtureCombination
    fixtureCombinationReused
    fixtureCombinationPrefixResolves
    fixtureCombinationFromPack
    fixtureLayered
    fixtureAllMeta
    ;

  # bats + the assertion/file/support helper libraries on BATS_LIB_PATH.
  batsWith = pkgs.bats.withLibraries (p: [
    p.bats-support
    p.bats-assert
    p.bats-file
  ]);

  # Single-skill artifacts.
  skill = fixture.packages.${system}.default;

  # Multi-skill artifacts.
  allSkills = fixtureAll.packages.${system}.default;
  alphaPkg = fixtureAll.packages.${system}."agent-skill-alpha";
  betaPkg = fixtureAll.packages.${system}."agent-skill-beta";

  # Rename fixtures. `renamedSkill` proves frontmatter normalization
  # (its SKILL.md declares a divergent `name:`). `renamedAlphaPkg` proves
  # the `renameFn` formula + provenance: alpha discovered under
  # tests/example-skills-dir becomes `nhooey-alpha-0123456-20240424`.
  renamedSkill = fixtureRename.packages.${system}.default;
  renamedAlphaName = "nhooey-alpha-0123456-20240424";
  renamedAlphaPkg = fixtureAllRenamed.packages.${system}."agent-skill-${renamedAlphaName}";

  # `withNamePrefix` fixtures: consumer-side prefix wrapping over a
  # pre-built single skill and a pre-built skills env. Built here (not
  # in flake.nix) because the wrapper takes per-system `pkgs`; checks.nix
  # already has `pkgs` in scope.
  wrappedSingleName = "gstack-example-skill";
  wrappedSingle = self.lib.withNamePrefix {
    inherit pkgs;
    namePrefix = "gstack";
    skill = skill;
  };
  unwrappedAlphaBetaEnv = self.lib.mkSkillsEnv {
    inherit pkgs;
    name = "alpha-beta-env";
    skills = [
      alphaPkg
      betaPkg
    ];
  };
  wrappedEnv = self.lib.withNamePrefix {
    inherit pkgs;
    namePrefix = "superpowers";
    skill = unwrappedAlphaBetaEnv;
  };

  # ── Marketplace / aggregation artifacts ──────────────────────────────
  # `lib.withNamePrefixSource` over fixtureAll → src-alpha / src-beta.
  prefixedSourceSet = self.lib.withNamePrefixSource {
    inherit nixpkgs system;
    namePrefix = "src";
    source = fixtureAll;
  };

  # A second upstream "source" flake with a distinct skill name (gamma) so
  # the aggregate merge can show a verbatim non-prefixed source contributes
  # its skill while its `default` / aggregate keys are filtered out.
  sourceGamma = self.lib.mkAllSkillsFlake {
    inherit nixpkgs;
    skillsDir = ./fixtures/examples/example-source-dir;
    name = "source-gamma";
    namespaceFn = _: "";
  };

  # The whole marketplace in one call: local base (example-skills-dir) + one
  # verbatim source (gamma) + one prefixed source (fixtureAll → src-*).
  agg = self.lib.mkAggregateSkillsFlake {
    inherit nixpkgs;
    skillsDir = ./fixtures/examples/example-skills-dir;
    name = "aggregate-base";
    namespaceFn = _: "";
    sources = [
      { source = sourceGamma; }
      {
        source = fixtureAll;
        prefix = "src";
      }
    ];
  };
  aggPkgs = agg.packages.${system};

  # The shared skill checks, and what they take from each fixture
  # repository under tests/fixtures/examples/example-skill-checks-*.
  skillChecks = import ../lib/skill-checks.nix { inherit pkgs; };
  skillCheckFixtures = {
    good = skillChecks.forRepository ./fixtures/examples/example-skill-checks-good;
    bad = skillChecks.forRepository ./fixtures/examples/example-skill-checks-bad;
    flake = skillChecks.forRepository ./fixtures/examples/example-skill-checks-flake;
    settings = skillChecks.forRepository ./fixtures/examples/example-skill-checks-settings;
    loop = skillChecks.forRepository ./fixtures/examples/example-skill-checks-loop;
    empty = skillChecks.forRepository ./fixtures/examples/example-skill-checks-empty;
  };

  mockHomeManager = import ./stubs/mock-home-manager.nix;
  mockHomeManagerLib = import ./stubs/mock-home-manager-lib.nix {
    lib = nixpkgs.lib;
  };
  mockDarwinHM = import ./stubs/mock-darwin.nix;

  mockSkillsCatalogAlphaPath = "${alphaPkg}/share/agent-skills/alpha";
  mockSkillsCatalog =
    let
      catalogJson = (pkgs.formats.json { }).generate "catalog.json" {
        version = 1;
        skills.alpha = {
          path = "skills/alpha";
          storePath = mockSkillsCatalogAlphaPath;
        };
        families.applications = [ "alpha" ];
      };
    in
    pkgs.linkFarm "mock-skills-catalog" [
      {
        name = "catalog.json";
        path = catalogJson;
      }
      {
        name = "skills/alpha";
        path = mockSkillsCatalogAlphaPath;
      }
    ];

  # Wraps a tests/integration/<name>.bats file as a flake check. The bats file
  # loads tests/helpers/bats-helpers.bash via $BATS_HELPERS and reads its
  # inputs (store paths, app paths) from env vars passed in `env`. bats
  # gives structured TAP output and real assertion diffs on failure.
  # Runs tests within a single .bats file in parallel across NIX_BUILD_CORES
  # using bats-core's built-in semaphore (--no-parallelize-across-files
  # avoids requiring GNU parallel).
  mkBatsCheck =
    {
      name,
      env ? { },
      extraInputs ? [ ],
    }:
    pkgs.runCommand "${name}-check"
      (
        {
          nativeBuildInputs = [
            batsWith
            pkgs.coreutils
          ]
          ++ extraInputs;
          BATS_HELPERS = ./helpers/bats-helpers.bash;
        }
        // env
      )
      ''
        set -euo pipefail
        jobs="''${NIX_BUILD_CORES:-1}"
        bats_args=(--print-output-on-failure)
        if [ "$jobs" -gt 1 ] 2>/dev/null; then
          bats_args+=(--jobs "$jobs" --no-parallelize-across-files)
        fi
        bats "''${bats_args[@]}" ${./integration}/${name}.bats
        touch "$out"
      '';

  # Build-time substring check over generated scripts (e.g., home-manager
  # reconcile scripts) so `nix flake check --no-build` never triggers IFD.
  mkFileSubstringsCheck =
    {
      name,
      checks,
    }:
    pkgs.runCommand "${name}-check"
      {
        nativeBuildInputs = [ pkgs.python3Minimal ];
      }
      (
        lib.concatMapStringsSep "\n" (
          c:
          lib.escapeShellArgs (
            [
              "python3"
              ./helpers/assert-file-substrings.py
              "--file"
              c.file
            ]
            ++ lib.concatMap (s: [
              "--require"
              s
            ]) (c.require or [ ])
            ++ lib.concatMap (s: [
              "--forbid"
              s
            ]) (c.forbid or [ ])
            ++ lib.optionals (c ? exact) [
              "--exact"
              c.exact
            ]
          )
        ) checks
        + "\ntouch \"$out\"\n"
      );

  # Extract the reconcile binary path from a home-manager activation script
  # without reading it during evaluation (preserves string context for
  # build-time checks).
  reconcileBinOf =
    ev:
    let
      data = ev.config.home.activation.agentSkillsNixReconcile.data;
      firstLine = builtins.head (lib.splitString "\n" data);
    in
    builtins.head (lib.splitString " " firstLine);

  # A pure-evaluation check: `cond` is asserted at eval time (so a failure
  # fails `nix flake check` with `msg`), and a trivial derivation stands
  # in as the check's build product. Used for the module-eval checks,
  # which are really Nix value/string assertions — no filesystem effects.
  mkEvalCheck =
    {
      name,
      cond,
      msg,
    }:
    assert lib.assertMsg cond msg;
    pkgs.runCommand "${name}-check" { } "touch \"$out\"";
in
{
  # ──────────────────────────────────────────────────────────────
  # Single-skill checks (mkSkillFlake).
  # ──────────────────────────────────────────────────────────────

  # The dev shell's `flake-checks` tool: argument parsing and the nix
  # command lines it builds, read through --dry-run (no nix in the sandbox).
  flake-checks-cli = mkBatsCheck {
    name = "flake-checks-cli";
    extraInputs = [ pkgs.git ];
    env.FLAKE_CHECKS = lib.getExe flakeChecks;
  };

  # `mkSkillFlake` exposes the skill under the prefixed key
  # `agent-skill-<name>`, never the bare name, so it can't collide with a
  # same-named entry in nixpkgs or an aggregator flake (e.g. `git`). The
  # prefixed key and `default` are the same derivation, and its
  # `packageKey` passthru names the key aggregators re-key by.
  example-skill-package-named =
    let
      pkgsOut = fixture.packages.${system};
      prefixed = pkgsOut."agent-skill-example-skill" or null;
    in
    mkEvalCheck {
      name = "example-skill-package-named";
      cond =
        prefixed != null
        && !(pkgsOut ? "example-skill")
        && prefixed.outPath == pkgsOut.default.outPath
        && prefixed.packageKey == "agent-skill-example-skill";
      msg =
        "example-skill-package-named: expected packages.agent-skill-example-skill "
        + "(same output as default, packageKey agent-skill-example-skill) and no "
        + "bare example-skill key. Got keys: "
        + builtins.toJSON (builtins.attrNames pkgsOut);
    };

  # Layout: required files present, plumbing/hidden absent, sentinel
  # JSON present with the expected required fields.
  example-skill-layout = mkBatsCheck {
    name = "example-skill-layout";
    extraInputs = [ pkgs.jq ];
    env.SKILL_ROOT = "${skill}/share/agent-skills/example-skill";
  };

  # ──────────────────────────────────────────────────────────────
  # `extraFiles` checks — loose top-level files at the skill source
  # root (the obra/superpowers case).
  # ──────────────────────────────────────────────────────────────

  # Positive: `extraFiles = [ "*.md" "*.sh" "*.dot" ]` against a source
  # with `visual-companion.md`, `helper.sh`, `graph.dot` at its root
  # ships all three at `$out/share/agent-skills/<name>/<basename>`.
  # The awk-normalized SKILL.md must NOT be clobbered (the `*.md` glob
  # matches SKILL.md too, but the installPhase orders extraFiles before
  # the awk pass so the normalized version wins).
  example-skill-extra-files-ships = mkBatsCheck {
    name = "example-skill-extra-files-ships";
    env.SKILL_ROOT = "${
      fixtureExtraFiles.packages.${system}.default
    }/share/agent-skills/example-skill-extra-files";
  };

  # Negative: same source, no `extraFiles` — the loose top-level files
  # are dropped per the standard whitelist. Regression guard for the
  # default-strict posture.
  example-skill-extra-files-off-drops = mkBatsCheck {
    name = "example-skill-extra-files-off-drops";
    env.SKILL_ROOT = "${
      fixtureExtraFilesOff.packages.${system}.default
    }/share/agent-skills/example-skill-extra-files";
  };

  # Glob with no matches: build succeeds and produces an install with
  # only the canonical surface (SKILL.md + references/), same as no
  # `extraFiles` at all. Mirrors how missing `references/` is silently
  # ignored.
  example-skill-extra-files-no-match = mkBatsCheck {
    name = "example-skill-extra-files-no-match";
    env.SKILL_ROOT = "${
      fixtureExtraFilesNoMatch.packages.${system}.default
    }/share/agent-skills/example-skill-extra-files";
  };

  # `extraFiles = [ "*" ]` against a source with a top-level
  # `companion-dir/` (NOT in `extraDirs`) ships every regular top-level
  # file but NOT the directory — the `[ -f "$f" ]` guard.
  example-skill-extra-files-dir-skip = mkBatsCheck {
    name = "example-skill-extra-files-dir-skip";
    env.SKILL_ROOT = "${
      fixtureExtraFilesDirSkip.packages.${system}.default
    }/share/agent-skills/example-skill-extra-files";
  };

  # `scriptInputs` wraps each executable in `scripts/` so it runs with
  # an empty caller PATH, leaves other files alone, and in
  # mkAllSkillsFlake applies only to the skills it names.
  example-skill-script-inputs = mkBatsCheck {
    name = "example-skill-script-inputs";
    env = {
      SKILL_ROOT = "${
        fixtureScriptInputs.packages.${system}.default
      }/share/agent-skills/example-skill-script-inputs";
      ALL_SKILLS_ROOT = "${fixtureAllScriptInputs.packages.${system}.default}/share/agent-skills";
    };
  };

  # ──────────────────────────────────────────────────────────────
  # Rename + frontmatter-normalization checks.
  # ──────────────────────────────────────────────────────────────

  # mkSkill rewrites the installed SKILL.md so its frontmatter `name:`
  # equals the canonical name even when the source declared a different
  # one; store dir + sentinel agree; schemaVersion is 2 and the
  # pre-rename name is recorded as originalSkillName.
  example-skill-rename-normalizes-frontmatter = mkBatsCheck {
    name = "example-skill-rename-normalizes-frontmatter";
    extraInputs = [ pkgs.jq ];
    env.RENAME_SKILL_ROOT = "${renamedSkill}/share/agent-skills/example-skill-renamed";
  };

  # mkAllSkillsFlake's renameFn formula: alpha is discovered and
  # remapped to a name encoding owner + short rev + git date. The
  # renamed name propagates to the store dir, the frontmatter, and the
  # sentinel; the pre-rename name survives as originalSkillName.
  example-skills-dir-rename-fn = mkBatsCheck {
    name = "example-skills-dir-rename-fn";
    extraInputs = [ pkgs.jq ];
    env = {
      RENAMED_ALPHA_PKG = renamedAlphaPkg;
      RENAMED_ALPHA_NAME = renamedAlphaName;
    };
  };

  # A renameFn whose output violates Claude Code's name rule must fail
  # eval (the assertion in mkSkill), not silently build an unloadable
  # skill. tryEval forcing the offending package's drvPath must report
  # failure.
  rename-rejects-invalid-name =
    let
      attempt = builtins.tryEval (
        let
          bad = self.lib.mkAllSkillsFlake {
            inherit nixpkgs;
            skillsDir = ./fixtures/examples/example-skills-dir;
            name = "invalid-rename";
            namespaceFn = _: "";
            renameFn = _: "Bad_Name";
          };
        in
        builtins.seq bad.packages.${system}."agent-skill-Bad_Name".drvPath true
      );
    in
    mkEvalCheck {
      name = "rename-rejects-invalid-name";
      cond = attempt.success == false;
      msg =
        "rename-rejects-invalid-name: an out-of-spec renamed name "
        + "(uppercase + underscore) must fail eval via the mkSkill name "
        + "assertion, but evaluation succeeded.";
    };

  # ──────────────────────────────────────────────────────────────
  # Multi-skill checks (mkAllSkillsFlake).
  # ──────────────────────────────────────────────────────────────

  # Discovery + aggregate builds: symlinkJoined output contains BOTH
  # alpha and beta SKILL.md files; non-skills are filtered out.
  example-skills-dir-aggregate-builds = mkBatsCheck {
    name = "example-skills-dir-aggregate-builds";
    env.ALL_SKILLS_ROOT = "${allSkills}/share/agent-skills";
  };

  # Per-skill packages exposed as packages.<system>.<name>.
  example-skills-dir-per-skill = mkBatsCheck {
    name = "example-skills-dir-per-skill";
    env = {
      ALPHA_PKG = alphaPkg;
      BETA_PKG = betaPkg;
    };
  };

  # ──────────────────────────────────────────────────────────────
  # homeManagerModules.default — primary activation surface.
  # ──────────────────────────────────────────────────────────────

  # Home-manager module evaluates: writes a non-empty
  # `home.activation.agentSkillsNixReconcile.data` that invokes both the
  # reconcile and reap binaries. Pure string assertion on the evaluated
  # activation text — no filesystem effects.
  home-manager-module-evaluates =
    let
      eval = nixpkgs.lib.evalModules {
        specialArgs.lib = mockHomeManagerLib;
        modules = [
          mockHomeManager
          self.homeManagerModules.default
          {
            _module.args.pkgs = pkgs;
            programs.agent-skills-nix = {
              enable = true;
              scope = "personal";
              skills = [
                alphaPkg
                betaPkg
              ];
            };
          }
        ];
      };
      data = eval.config.home.activation.agentSkillsNixReconcile.data;
    in
    mkEvalCheck {
      name = "home-manager-module-evaluates";
      cond =
        data != ""
        && lib.hasInfix "/bin/reconcile-home-manager" data
        && lib.hasInfix "/bin/reap-home-manager" data
        && lib.hasInfix "--scope=personal" data;
      msg =
        "home-manager-module-evaluates: activation data must invoke "
        + "reconcile + reap with --scope=personal; got:\n${data}";
    };

  # Home-manager module Antigravity global skills linking via `home.file` +
  # `config.lib.file.mkOutOfStoreSymlink`:
  #   - personal scope (default `claude-code`) links both Antigravity CLI
  #     global skills paths to `"${homeDirectory}/.claude/skills"`
  #   - custom scope targets `cfg.root`
  #   - `linkAntigravityGlobalSkills = false` emits no `home.file` entries
  #   - `scope = "project"` emits no `home.file` entries
  #   - `agent = "antigravity"` skips the self-link
  #     `.gemini/antigravity-cli/skills` while still linking
  #     `.gemini/config/skills`
  home-manager-module-antigravity-global-skills-link =
    let
      evalFilesWith =
        cfg:
        (nixpkgs.lib.evalModules {
          specialArgs.lib = mockHomeManagerLib;
          modules = [
            mockHomeManager
            self.homeManagerModules.default
            {
              _module.args.pkgs = pkgs;
              programs.agent-skills-nix = {
                enable = true;
                skills = [ alphaPkg ];
              }
              // cfg;
            }
          ];
        }).config.home.file;
      expectLink = target: {
        __outOfStoreSymlink = true;
        inherit target;
      };
      personalFiles = evalFilesWith { scope = "personal"; };
      customFiles = evalFilesWith {
        scope = "custom";
        root = "/home/test/.agents/skills";
      };
      disabledFiles = evalFilesWith {
        scope = "personal";
        linkAntigravityGlobalSkills = false;
      };
      projectFiles = evalFilesWith { scope = "project"; };
      antigravityFiles = evalFilesWith {
        scope = "personal";
        agent = "antigravity";
      };
    in
    mkEvalCheck {
      name = "home-manager-module-antigravity-global-skills-link";
      cond =
        builtins.attrNames personalFiles == [
          ".gemini/antigravity-cli/skills"
          ".gemini/config/skills"
        ]
        && personalFiles.".gemini/antigravity-cli/skills".source == expectLink "/home/test/.claude/skills"
        && personalFiles.".gemini/config/skills".source == expectLink "/home/test/.claude/skills"
        &&
          builtins.attrNames customFiles == [
            ".gemini/antigravity-cli/skills"
            ".gemini/config/skills"
          ]
        && customFiles.".gemini/antigravity-cli/skills".source == expectLink "/home/test/.agents/skills"
        && customFiles.".gemini/config/skills".source == expectLink "/home/test/.agents/skills"
        && disabledFiles == { }
        && projectFiles == { }
        && builtins.attrNames antigravityFiles == [ ".gemini/config/skills" ]
        && !(antigravityFiles ? ".gemini/antigravity-cli/skills")
        &&
          antigravityFiles.".gemini/config/skills".source
          == expectLink "/home/test/.gemini/antigravity-cli/skills";
      msg =
        "home-manager-module-antigravity-global-skills-link: unexpected home.file entries.\n"
        + "personal: ${builtins.toJSON personalFiles}\n"
        + "custom: ${builtins.toJSON customFiles}\n"
        + "disabled: ${builtins.toJSON disabledFiles}\n"
        + "project: ${builtins.toJSON projectFiles}\n"
        + "antigravity: ${builtins.toJSON antigravityFiles}";
    };

  # autoDiscover flag: when `true`, packages in `home.packages` that
  # carry `passthru.isFlakeSkill` are reconciled in addition to whatever
  # is in `skills`. Default (`false`) must leave them out. The gating is
  # verified at build time against the generated reconcile scripts so
  # `nix flake check --no-build` avoids IFD.
  home-manager-module-autodiscovers =
    let
      evalWith =
        {
          autoDiscover,
          homePackages,
          skills,
        }:
        nixpkgs.lib.evalModules {
          specialArgs.lib = mockHomeManagerLib;
          modules = [
            mockHomeManager
            self.homeManagerModules.default
            {
              _module.args.pkgs = pkgs;
              programs.agent-skills-nix = {
                enable = true;
                scope = "personal";
                inherit skills autoDiscover;
              };
              home.packages = homePackages;
            }
          ];
        };

      onBin = reconcileBinOf (evalWith {
        autoDiscover = true;
        homePackages = [
          alphaPkg
          betaPkg
          pkgs.hello
        ];
        skills = [ ];
      });
      offBin = reconcileBinOf (evalWith {
        autoDiscover = false;
        homePackages = [
          alphaPkg
          betaPkg
        ];
        skills = [ ];
      });
    in
    mkFileSubstringsCheck {
      name = "home-manager-module-autodiscovers";
      checks = [
        {
          file = onBin;
          # autoDiscover = true: alpha + beta picked up from home.packages;
          # the unrelated `hello` is filtered out.
          require = [
            ''"alpha:/nix/store/''
            ''"beta:/nix/store/''
          ];
          forbid = [ ''"hello:'' ];
        }
        {
          file = offBin;
          # autoDiscover = false (default): empty skills list, so neither
          # alpha nor beta is referenced.
          forbid = [
            ''"alpha:/nix/store/''
            ''"beta:/nix/store/''
          ];
        }
      ];
    };

  # ──────────────────────────────────────────────────────────────
  # mkSkillsEnv — multi-skill env (`pkgs.buildEnv` analogue).
  # ──────────────────────────────────────────────────────────────

  # `mkSkillsEnv` must produce a `symlinkJoin`-style drv that:
  #   - includes every member skill's files (via symlinks), AND
  #   - carries `passthru.isFlakeSkillsEnv = true` plus a
  #     `flakeSkillsEnv = [{ name; drv; }]` list keyed by each
  #     member's `passthru.flakeSkillName`.
  # The contract is what lets the home-manager-module expand a single
  # env entry back into per-skill records on activation.
  mk-skills-env-passthru =
    let
      env = self.lib.mkSkillsEnv {
        inherit pkgs;
        name = "skills-env-alpha-beta";
        skills = [
          alphaPkg
          betaPkg
        ];
      };
    in
    mkEvalCheck {
      name = "mk-skills-env-passthru";
      cond =
        (env.passthru.isFlakeSkillsEnv or false)
        && (builtins.length env.passthru.flakeSkillsEnv == 2)
        && (lib.elem "alpha" (map (m: m.name) env.passthru.flakeSkillsEnv))
        && (lib.elem "beta" (map (m: m.name) env.passthru.flakeSkillsEnv))
        && (lib.all (
          m: m.drv ? passthru && m.drv.passthru.isFlakeSkill or false
        ) env.passthru.flakeSkillsEnv);
      msg =
        "mk-skills-env-passthru: env must carry isFlakeSkillsEnv=true "
        + "and flakeSkillsEnv=[{name=alpha; ...} {name=beta; ...}] with "
        + "each member's drv carrying isFlakeSkill=true.";
    };

  # Passing a skills-env into `programs.agent-skills-nix.skills` must expand
  # back into its member skills in the reconcile script — so a single
  # env entry installs N separate `~/.claude/skills/<name>/` trees, not
  # one nested env tree.
  home-manager-module-expands-skills-env =
    let
      env = self.lib.mkSkillsEnv {
        inherit pkgs;
        name = "skills-env-alpha-beta";
        skills = [
          alphaPkg
          betaPkg
        ];
      };
      eval = nixpkgs.lib.evalModules {
        specialArgs.lib = mockHomeManagerLib;
        modules = [
          mockHomeManager
          self.homeManagerModules.default
          {
            _module.args.pkgs = pkgs;
            programs.agent-skills-nix = {
              enable = true;
              scope = "personal";
              skills = [ env ];
            };
          }
        ];
      };
    in
    mkFileSubstringsCheck {
      name = "home-manager-module-expands-skills-env";
      checks = [
        {
          file = reconcileBinOf eval;
          require = [
            ''"alpha:/nix/store/''
            ''"beta:/nix/store/''
          ];
        }
      ];
    };

  # ──────────────────────────────────────────────────────────────
  # withNamePrefix — consumer-side prefix wrapper.
  # ──────────────────────────────────────────────────────────────

  # Wrapping a single skill: install dir, frontmatter, sentinel are all
  # rewritten to the prefixed name. originalSkillName + managedBy are
  # preserved so traceability back to the upstream lineage survives.
  with-name-prefix-single = mkBatsCheck {
    name = "with-name-prefix-single";
    extraInputs = [ pkgs.jq ];
    env.WRAPPED_SKILL_ROOT = "${wrappedSingle}/share/agent-skills/${wrappedSingleName}";
  };

  # Wrapping a skills env: every member dir is prefix-renamed, frontmatter
  # and sentinel match per member, originals don't survive.
  with-name-prefix-env = mkBatsCheck {
    name = "with-name-prefix-env";
    extraInputs = [ pkgs.jq ];
    env.WRAPPED_ENV_ROOT = "${wrappedEnv}/share/agent-skills";
  };

  # The wrapped env carries `isFlakeSkillsEnv = true` and a
  # `flakeSkillsEnv` list whose members carry `isFlakeSkill = true`
  # under prefixed names — the contract home-manager activation relies
  # on to expand the env into per-skill records.
  with-name-prefix-passthru = mkEvalCheck {
    name = "with-name-prefix-passthru";
    cond =
      (wrappedSingle.passthru.isFlakeSkill or false)
      && wrappedSingle.passthru.flakeSkillName == wrappedSingleName
      && (wrappedEnv.passthru.isFlakeSkillsEnv or false)
      && (builtins.length wrappedEnv.passthru.flakeSkillsEnv == 2)
      && (lib.elem "superpowers-alpha" (map (m: m.name) wrappedEnv.passthru.flakeSkillsEnv))
      && (lib.elem "superpowers-beta" (map (m: m.name) wrappedEnv.passthru.flakeSkillsEnv))
      && (lib.all (
        m: m.drv ? passthru && (m.drv.passthru.isFlakeSkill or false)
      ) wrappedEnv.passthru.flakeSkillsEnv);
    msg =
      "with-name-prefix-passthru: wrapped single must carry "
      + "isFlakeSkill=true + flakeSkillName='${wrappedSingleName}'; wrapped "
      + "env must carry isFlakeSkillsEnv=true and flakeSkillsEnv=["
      + "{name=superpowers-alpha;...} {name=superpowers-beta;...}] with "
      + "each drv carrying isFlakeSkill=true.";
  };

  # A wrapped env passed into `programs.agent-skills-nix.skills` must expand
  # back into its prefixed members in the reconcile script — so home-manager
  # activation actually installs `superpowers-alpha/` and `superpowers-beta/`,
  # not a nested env tree.
  with-name-prefix-home-manager-expands =
    let
      eval = nixpkgs.lib.evalModules {
        specialArgs.lib = mockHomeManagerLib;
        modules = [
          mockHomeManager
          self.homeManagerModules.default
          {
            _module.args.pkgs = pkgs;
            programs.agent-skills-nix = {
              enable = true;
              scope = "personal";
              skills = [ wrappedEnv ];
            };
          }
        ];
      };
    in
    mkFileSubstringsCheck {
      name = "with-name-prefix-home-manager-expands";
      checks = [
        {
          file = reconcileBinOf eval;
          require = [
            ''"superpowers-alpha:/nix/store/''
            ''"superpowers-beta:/nix/store/''
          ];
          # The originals must not leak through alongside the prefixed
          # versions — that would double-install under both names.
          forbid = [
            ''"alpha:/nix/store/''
            ''"beta:/nix/store/''
          ];
        }
      ];
    };

  # An invalid `namePrefix` (uppercase, underscore, …) must fail eval
  # with a clear message — same posture as `rename-rejects-invalid-name`.
  with-name-prefix-rejects-invalid =
    let
      attempt = builtins.tryEval (
        let
          bad = self.lib.withNamePrefix {
            inherit pkgs;
            namePrefix = "Bad_Prefix";
            skill = skill;
          };
        in
        builtins.seq bad.drvPath true
      );
    in
    mkEvalCheck {
      name = "with-name-prefix-rejects-invalid";
      cond = attempt.success == false;
      msg =
        "with-name-prefix-rejects-invalid: a namePrefix violating "
        + "^[a-z0-9][a-z0-9-]*$ must fail eval, but evaluation succeeded.";
    };

  # ──────────────────────────────────────────────────────────────
  # Marketplace / aggregation helpers.
  # ──────────────────────────────────────────────────────────────

  # `lib.withNamePrefixSource` returns one {name;drv;} per source skill,
  # names are `<prefix>-<old>`, each drv is a real flake-skill, and the
  # source's default/aggregate keys are excluded (filtered by packagePrefix).
  with-name-prefix-source = mkEvalCheck {
    name = "with-name-prefix-source";
    cond =
      (builtins.length prefixedSourceSet == 2)
      && (lib.elem "src-alpha" (map (s: s.name) prefixedSourceSet))
      && (lib.elem "src-beta" (map (s: s.name) prefixedSourceSet))
      && (lib.all (s: s.drv.passthru.isFlakeSkill or false) prefixedSourceSet)
      && (lib.all (s: s.drv.passthru.flakeSkillName == s.name) prefixedSourceSet);
    msg =
      "with-name-prefix-source: expected exactly [{name=src-alpha;...} "
      + "{name=src-beta;...}] with each drv carrying isFlakeSkill=true and a "
      + "matching flakeSkillName; the source's default/aggregate keys must be "
      + "filtered out.";
  };

  # `lib.mkAggregateSkillsFlake` merges base + every source's keys, and the
  # latent verbatim-merge bug stays fixed: a source's `default` / aggregate
  # keys never leak into the merge, so the base aggregates survive.
  aggregate-skills-flake-merge = mkEvalCheck {
    name = "aggregate-skills-flake-merge";
    cond =
      # base skills.
      (aggPkgs ? "agent-skill-alpha")
      && (aggPkgs ? "agent-skill-beta")
      # verbatim (non-prefixed) source.
      && (aggPkgs ? "agent-skill-gamma")
      # prefixed source.
      && (aggPkgs ? "agent-skill-src-alpha")
      && (aggPkgs ? "agent-skill-src-beta")
      # base aggregate keys present (the `default` alias + the base's own
      # `name`)...
      && (aggPkgs ? "default")
      && (aggPkgs ? "aggregate-base")
      # ...and they are *base's* (name "aggregate-base"), proving no source
      # default/aggregate overwrote them.
      && lib.hasInfix "aggregate-base" aggPkgs.default.name
      && lib.hasInfix "aggregate-base" aggPkgs."aggregate-base".name
      # The sources' aggregate names must not have leaked in as keys.
      && !(aggPkgs ? "source-gamma")
      && !(aggPkgs ? "example-skills-dir");
    msg =
      "aggregate-skills-flake-merge: merged package set must contain base "
      + "(agent-skill-alpha/beta) + verbatim source (agent-skill-gamma) + "
      + "prefixed source (agent-skill-src-alpha/beta), with default and the "
      + "base aggregate key (aggregate-base) still pointing at the base "
      + "aggregate and no source aggregate leaking in.";
  };

  # The package-set arm of the same filter: the aggregate exposes exactly the
  # cherry-picked skill's key and not the dropped sibling's, for both the
  # verbatim (`agent-skill-alpha`) and prefixed (`agent-skill-px-alpha`)
  # sources.
  aggregate-cherry-pick-packages = mkEvalCheck {
    name = "aggregate-cherry-pick-packages";
    cond =
      builtins.attrNames fixtureAggCherryPick.packages.${system} == [ "agent-skill-alpha" ]
      && builtins.attrNames fixtureAggCherryPickPrefixed.packages.${system} == [ "agent-skill-px-alpha" ];
    msg = "cherry-pick package set must contain only the selected skill's key";
  };

  # Package-set and env-membership checks for `exclude` on single sources,
  # combinations, re-used combinations, and overlapping allowlists.
  aggregate-exclude-packages =
    let
      comboEnvNames = map (m: m.name) fixtureCombinationExclude.env.${system}.passthru.flakeSkillsEnv;
      overlapEnvNames = map (
        m: m.name
      ) fixtureCombinationExcludeOverlap.env.${system}.passthru.flakeSkillsEnv;
    in
    mkEvalCheck {
      name = "aggregate-exclude-packages";
      cond =
        builtins.attrNames fixtureAggExclude.packages.${system} == [ "agent-skill-alpha" ]
        && builtins.attrNames fixtureAggExcludePrefixed.packages.${system} == [ "agent-skill-px-alpha" ]
        && builtins.attrNames fixtureAggExcludeOverlapSkills.packages.${system} == [ "agent-skill-alpha" ]
        && builtins.attrNames fixtureCombinationExclude.packages.${system} == [ "agent-skill-alpha" ]
        && comboEnvNames == [ "alpha" ]
        &&
          builtins.attrNames fixtureCombinationReusedExclude.packages.${system} == [
            "agent-skill-alpha"
            "agent-skill-beta"
          ]
        && builtins.attrNames fixtureCombinationExcludeOverlap.packages.${system} == [ "agent-skill-alpha" ]
        && overlapEnvNames == [ "alpha" ]
        && builtins.attrNames fixtureAggExcludeByKey.packages.${system} == [ "agent-skill-obra-tdd" ];
      msg = "aggregate-exclude-packages: excluded skills must be omitted from packages and combination envs.";
    };

  # Error handling: unknown skill names in per-source `exclude`, names absent
  # from a source's `skills` allowlist, unknown names in combination top-level
  # `exclude`, and ambiguous bare names in `exclude` must all fail evaluation.
  aggregate-exclude-errors = mkEvalCheck {
    name = "aggregate-exclude-errors";
    cond =
      (builtins.tryEval (builtins.attrNames fixtureAggExcludeUnknownSource.packages.${system})).success
      == false
      &&
        (builtins.tryEval (builtins.attrNames fixtureAggExcludeNotInAllowlist.packages.${system})).success
        == false
      &&
        (builtins.tryEval (builtins.attrNames fixtureCombinationExcludeUnknown.packages.${system})).success
        == false
      &&
        (builtins.tryEval (builtins.attrNames fixtureAggExcludeAmbiguousBare.packages.${system})).success
        == false;
    msg = "aggregate-exclude-errors: unknown, out-of-allowlist, or ambiguous excluded skill names must fail eval.";
  };

  # A bare cherry-pick of a name that resolves to two distinct packages
  # (same `flakeSkillName`, different keys) is a hard, cause-first ambiguity
  # error — not the downstream dup-key / duplicate-install-name guard.
  aggregate-ambiguous-bare-throws = mkEvalCheck {
    name = "aggregate-ambiguous-bare-throws";
    cond =
      (builtins.tryEval (builtins.attrNames fixtureAggAmbiguousBare.packages.${system})).success == false;
    msg = "aggregate-ambiguous-bare-throws: a bare cherry-pick resolving to two packages must fail eval.";
  };

  # The escape hatch: selecting by exact package key disambiguates → exactly
  # one record, so the aggregate exposes only that key and builds green.
  aggregate-key-select-disambiguates = mkEvalCheck {
    name = "aggregate-key-select-disambiguates";
    cond =
      builtins.attrNames fixtureAggKeySelect.packages.${system} == [ "agent-skill-obra-tdd" ]
      && builtins.seq fixtureAggKeySelect.packages.${system}."agent-skill-obra-tdd".drvPath true;
    msg =
      "aggregate-key-select-disambiguates: selecting by exact package key must pick exactly "
      + "one record and build.";
  };

  # A valid key-select alongside a typo still reports the typo via the
  # `unknown` path — the new ambiguity check (checked first) doesn't swallow
  # it, because the bare ambiguous name isn't in the selector list.
  aggregate-key-select-typo-throws = mkEvalCheck {
    name = "aggregate-key-select-typo-throws";
    cond =
      (builtins.tryEval (builtins.attrNames fixtureAggKeySelectTypo.packages.${system})).success == false;
    msg = "aggregate-key-select-typo-throws: a typo alongside a valid key-select must still fail via the unknown path.";
  };

  # ──────────────────────────────────────────────────────────────
  # mkCombination — an aggregate that is also a source, plus an env.
  # ──────────────────────────────────────────────────────────────

  # Source-ability: re-aggregating a combination must surface its prefixed
  # key, which needs the combination to expose `packages`.
  combination-source-able = mkEvalCheck {
    name = "combination-source-able";
    cond = fixtureCombinationReused.packages.${system} ? "agent-skill-cx-gamma";
    msg =
      "combination-source-able: re-aggregating a combination as a source "
      + "must expose its prefixed key (agent-skill-cx-gamma), proving a combination "
      + "is itself a valid mkAggregateSkillsFlake source. Got keys: "
      + lib.concatStringsSep ", " (builtins.attrNames fixtureCombinationReused.packages.${system});
  };

  # ──────────────────────────────────────────────────────────────
  # Owner-namespaced package keys + duplicate-install-name guards.
  # ──────────────────────────────────────────────────────────────

  # The default `namespaceFn` (ctx.source.owner) namespaces package keys by
  # owner while the installed identity stays bare.
  package-key-owner-namespaced =
    let
      ownerPkgs = fixtureAllOwner.packages.${system};
    in
    mkEvalCheck {
      name = "package-key-owner-namespaced";
      cond =
        (ownerPkgs ? "agent-skill-acme-alpha")
        && (ownerPkgs ? "agent-skill-acme-beta")
        && (ownerPkgs ? "agent-skills-acme-all")
        && (ownerPkgs ? "default")
        && ownerPkgs."agent-skill-acme-alpha".passthru.flakeSkillName == "alpha";
      msg =
        "package-key-owner-namespaced: the source owner must namespace package "
        + "keys (agent-skill-acme-alpha, agent-skills-acme-all) while the "
        + "installed skill name stays bare (alpha).";
    };

  # `bySkillName` indexes per-skill drvs by bare installed name, excluding
  # the aggregate envs, regardless of how the package keys are namespaced.
  by-skill-name-output = mkEvalCheck {
    name = "by-skill-name-output";
    cond =
      (fixtureAll.bySkillName.${system} ? "alpha")
      && (fixtureAll.bySkillName.${system} ? "beta")
      && !(fixtureAll.bySkillName.${system} ? "default")
      && (fixtureAllOwner.bySkillName.${system} ? "alpha")
      && fixtureAllOwner.bySkillName.${system}.alpha.passthru.flakeSkillName == "alpha";
    msg =
      "by-skill-name-output: bySkillName must index per-skill drvs by bare "
      + "installed name (excluding aggregates), regardless of key namespace.";
  };

  # `namespaceFn = _: ""` opts out: keys are the bare `agent-skill-<name>`.
  package-key-namespace-omitted = mkEvalCheck {
    name = "package-key-namespace-omitted";
    cond =
      (fixtureAll.packages.${system} ? "agent-skill-alpha")
      && !(fixtureAll.packages.${system} ? "agent-skill-acme-alpha");
    msg = "package-key-namespace-omitted: an empty namespace must yield bare agent-skill-<name> keys.";
  };

  # Recursive discovery: skills nested under grouping folders
  # (group-one/nested-alpha, group-two/deeper/nested-beta) are found at any
  # depth, a depth-1 skill (top-flat) still works alongside them, and a
  # grouping folder with no SKILL.md beneath it contributes nothing.
  discover-skills-recursive =
    let
      nested =
        (self.lib.mkAllSkillsFlake {
          inherit nixpkgs;
          skillsDir = ./fixtures/examples/example-nested-dir;
          namespaceFn = _: "";
        }).packages.${system};
    in
    mkEvalCheck {
      name = "discover-skills-recursive";
      cond =
        (nested ? "agent-skill-top-flat")
        && (nested ? "agent-skill-nested-alpha")
        && (nested ? "agent-skill-nested-beta")
        && !(nested ? "agent-skill-group-one")
        && !(nested ? "agent-skill-group-two")
        && !(nested ? "agent-skill-deeper")
        && !(nested ? "agent-skill-empty-group")
        && !(nested ? "agent-skill-not-a-skill");
      msg = "discover-skills-recursive: skills must be discovered at any depth and group folders must never become skills.";
    };

  # No `source` (owner unresolvable) under the default `namespaceFn` is a
  # hard eval error, never a silently un-namespaced key.
  namespace-null-throws = mkEvalCheck {
    name = "namespace-null-throws";
    cond =
      (builtins.tryEval (
        builtins.attrNames
          (self.lib.mkAllSkillsFlake {
            inherit nixpkgs;
            skillsDir = ./fixtures/examples/example-skills-dir;
          }).packages.${system}
      )).success == false;
    msg = "namespace-null-throws: a null namespace (no source) must fail eval, not produce un-namespaced keys.";
  };

  # A local/ownerless source URL resolves the owner to null → same hard error.
  namespace-local-url-throws = mkEvalCheck {
    name = "namespace-local-url-throws";
    cond =
      (builtins.tryEval (
        builtins.attrNames
          (self.lib.mkAllSkillsFlake {
            inherit nixpkgs;
            skillsDir = ./fixtures/examples/example-skills-dir;
            source = {
              url = "git+file:///Users/me/myrepo";
            };
          }).packages.${system}
      )).success == false;
    msg = "namespace-local-url-throws: a local (ownerless) source URL must fail eval.";
  };

  # Two distinct skills that install under the same name must fail when
  # bundled into one env.
  env-duplicate-name-throws =
    let
      mkDup =
        src:
        (self.lib.mkSkillFlake {
          inherit nixpkgs src;
          skillName = "dup";
          namespaceFn = _: "";
        }).packages.${system}.default;
      attempt = builtins.tryEval (
        builtins.seq
          (self.lib.mkSkillsEnv {
            inherit pkgs;
            name = "dup-env";
            skills = [
              (mkDup ./fixtures/examples/example-skill)
              (mkDup ./fixtures/examples/example-skill-rename)
            ];
          }).drvPath
          true
      );
    in
    mkEvalCheck {
      name = "env-duplicate-name-throws";
      cond = attempt.success == false;
      msg = "env-duplicate-name-throws: two distinct skills sharing an install name must fail in mkSkillsEnv.";
    };

  # The same collision across two combination sources (distinct package
  # keys, same install name) must fail the union guard.
  combination-duplicate-name-throws =
    let
      collide = self.lib.mkCombination {
        inherit nixpkgs;
        name = "collide";
        sources = [
          {
            source = self.lib.mkAllSkillsFlake {
              inherit nixpkgs;
              skillsDir = ./fixtures/examples/example-skills-dir;
              name = "collide-a";
              namespaceFn = _: "";
            };
          }
          {
            # Distinct package key (namespace "x") but the same install name
            # "alpha" as the source above — isolates the install-name guard
            # from the package-key guard.
            source = self.lib.mkSkillFlake {
              inherit nixpkgs;
              skillName = "alpha";
              src = ./fixtures/examples/example-skill;
              namespaceFn = _: "x";
            };
          }
        ];
      };
      attempt = builtins.tryEval (builtins.seq collide.packages.${system} true);
    in
    mkEvalCheck {
      name = "combination-duplicate-name-throws";
      cond = attempt.success == false;
      msg = "combination-duplicate-name-throws: two sources installing the same name must fail the union guard.";
    };

  # A per-source `prefix` resolves what would otherwise be a duplicate
  # install name, so the union builds and exposes all three keys.
  combination-prefix-resolves-collision = mkEvalCheck {
    name = "combination-prefix-resolves-collision";
    cond =
      (fixtureCombinationPrefixResolves.packages.${system} ? "agent-skill-alpha")
      && (fixtureCombinationPrefixResolves.packages.${system} ? "agent-skill-beta")
      && (fixtureCombinationPrefixResolves.packages.${system} ? "agent-skill-bx-alpha")
      && builtins.seq fixtureCombinationPrefixResolves.env.${system}.drvPath true;
    msg = "combination-prefix-resolves-collision: a per-source prefix must resolve a duplicate install name.";
  };

  # A source entry's `pack` cherry-picks exactly the named bundle's members
  # (here `agent-skills-pack-mini` = just `alpha`), read from the env, then
  # `prefix` brands them — so the union has `agent-skill-fp-alpha` and not beta.
  combination-pack-selects-bundle-members = mkEvalCheck {
    name = "combination-pack-selects-bundle-members";
    cond =
      (fixtureCombinationFromPack.packages.${system} ? "agent-skill-fp-alpha")
      && !(fixtureCombinationFromPack.packages.${system} ? "agent-skill-fp-beta");
    msg = "combination-pack-selects-bundle-members: `pack` must cherry-pick exactly the bundle's members.";
  };

  # The added surface: `env.<sys>` is a single mkSkillsEnv derivation
  # (`isFlakeSkillsEnv`) whose members are the combination's prefixed skills.
  combination-env = mkEvalCheck {
    name = "combination-env";
    cond =
      let
        env = fixtureCombination.env.${system};
      in
      lib.isDerivation env
      && (env.passthru.isFlakeSkillsEnv or false)
      && (map (m: m.name) env.passthru.flakeSkillsEnv) == [ "cx-gamma" ]
      && (lib.all (m: m.drv.passthru.isFlakeSkill or false) env.passthru.flakeSkillsEnv);
    msg =
      "combination-env: env.<sys> must be a derivation carrying "
      + "isFlakeSkillsEnv=true with members [cx-gamma], each drv a real "
      + "flake-skill (isFlakeSkill=true).";
  };

  # ──────────────────────────────────────────────────────────────
  # darwinModules.default — forwarding shim into home-manager.
  # ──────────────────────────────────────────────────────────────

  # The darwin shim copies `services.agent-skills-nix.*` through to
  # `home-manager.users.<user>.programs.agent-skills-nix.*`. Asserts on the
  # propagated values, not on activation text — the home-manager
  # module's tests already cover that side.
  darwin-shim-forwards =
    let
      eval = nixpkgs.lib.evalModules {
        modules = [
          mockDarwinHM
          self.darwinModules.default
          {
            _module.args.pkgs = pkgs;
            services.agent-skills-nix = {
              enable = true;
              user = "alice";
              skills = [
                alphaPkg
                betaPkg
              ];
              autoDiscover = true;
              agent = "codex";
              scope = "custom";
              root = "/custom/skills";
              linkAntigravityGlobalSkills = false;
              antigravityGlobalSkillPaths = [ ".gemini/antigravity-cli/skills" ];
            };
          }
        ];
      };

      forwarded = eval.config.home-manager.users.alice.programs.agent-skills-nix;
      importsList = eval.config.home-manager.users.alice.imports;
    in
    mkEvalCheck {
      name = "darwin-shim-forwards";
      cond =
        builtins.length importsList == 1
        && forwarded.enable == true
        && forwarded.autoDiscover == true
        && forwarded.agent == "codex"
        && forwarded.scope == "custom"
        && forwarded.root == "/custom/skills"
        && forwarded.linkAntigravityGlobalSkills == false
        && forwarded.antigravityGlobalSkillPaths == [ ".gemini/antigravity-cli/skills" ]
        && builtins.length forwarded.skills == 2;
      msg =
        "darwin-shim-forwards: forwarded values mismatch: "
        + builtins.toJSON {
          imports = builtins.length importsList;
          inherit (forwarded)
            enable
            autoDiscover
            agent
            scope
            root
            ;
          skills = builtins.length forwarded.skills;
        };
    };

  # `services.agent-skills-nix.user` defaults to `system.primaryUser` so
  # darwin consumers with that option set don't have to name the user
  # twice. Explicit overrides still win (covered by
  # darwin-shim-forwards).
  darwin-shim-defaults-user-from-system-primary =
    let
      eval = nixpkgs.lib.evalModules {
        modules = [
          mockDarwinHM
          self.darwinModules.default
          {
            _module.args.pkgs = pkgs;
            # No explicit `services.agent-skills-nix.user` — it must pick up
            # "bob" from system.primaryUser below.
            services.agent-skills-nix = {
              enable = true;
              scope = "personal";
              skills = [ alphaPkg ];
            };
            system.primaryUser = "bob";
          }
        ];
      };

      forwarded = eval.config.home-manager.users.bob.programs.agent-skills-nix;
    in
    mkEvalCheck {
      name = "darwin-shim-defaults-user";
      cond = forwarded.enable == true && builtins.length forwarded.skills == 1;
      msg = "darwin-shim-defaults-user: shim did not forward under " + "system.primaryUser 'bob'";
    };

  # ──────────────────────────────────────────────────────────────
  # The shared skill checks every skill repository gets
  # (lib/skill-checks.nix), on the tests/example-skill-checks-* fixtures.
  # ──────────────────────────────────────────────────────────────

  # Each rule of the skill-layout check, broken by one skill of the bad
  # fixture, and kept by every skill of the good one; a link loop, which
  # stops the check, by the loop fixture's skill; and a skills folder with
  # no skill by the empty fixture.
  skill-layout-check = mkBatsCheck {
    name = "skill-layout-check";
    extraInputs = [ pkgs.jq ];
    env = {
      SKILL_LAYOUT_CHECK = lib.getExe skillChecks.programs.skill-layout;
      GOOD_SETTINGS = skillCheckFixtures.good.input;
      GOOD_SKILLS = skillCheckFixtures.good.skills;
      BAD_SETTINGS = skillCheckFixtures.bad.input;
      BAD_SKILLS = skillCheckFixtures.bad.skills;
      LOOP_SETTINGS = skillCheckFixtures.loop.input;
      LOOP_SKILLS = skillCheckFixtures.loop.skills;
      EMPTY_SETTINGS = skillCheckFixtures.empty.input;
      EMPTY_SKILLS = skillCheckFixtures.empty.skills;
    };
  };

  # Each rule of the skill-description check, the same way, with the
  # skill-flake rule broken by the flake fixture's skills and a skills
  # folder with no skill by the empty fixture.
  skill-description-check = mkBatsCheck {
    name = "skill-description-check";
    extraInputs = [ pkgs.jq ];
    env = {
      SKILL_DESCRIPTION_CHECK = lib.getExe skillChecks.programs.skill-description;
      GOOD_SETTINGS = skillCheckFixtures.good.input;
      GOOD_SKILLS = skillCheckFixtures.good.skills;
      BAD_SETTINGS = skillCheckFixtures.bad.input;
      BAD_SKILLS = skillCheckFixtures.bad.skills;
      FLAKE_SETTINGS = skillCheckFixtures.flake.input;
      FLAKE_SKILLS = skillCheckFixtures.flake.skills;
      EMPTY_SETTINGS = skillCheckFixtures.empty.input;
      EMPTY_SKILLS = skillCheckFixtures.empty.skills;
    };
  };

  # The checks a skill repository gets, as built for the good fixture: all
  # pass in the sandbox.
  skill-checks-good-layout = skillCheckFixtures.good.checks.skill-layout;
  skill-checks-good-description = skillCheckFixtures.good.checks.skill-description;
  skill-checks-good-lint = skillCheckFixtures.good.checks.skill-lint;

  # Standalone Python unit & fixture tests for unified `skill-lint` and
  # `skill-preferences-check` (precedence, missing layers, missing required
  # keys, stale/removed keys, changed defaults, invalid values, unknown keys).
  skill-lint-and-preferences-tests =
    pkgs.runCommand "skill-lint-and-preferences-tests-check"
      {
        src = lib.fileset.toSource {
          root = ../.;
          fileset = lib.fileset.unions [
            ../lib/python
            ./unit
            ./fixtures/skill-lint
            ./fixtures/skill-preferences
          ];
        };
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        python3 -I -m unittest discover -s "$src/tests/unit" -v
        touch "$out"
      '';

  # Unified `skill-lint` CLI against the standalone passing fixture.
  skill-lint-passing-fixture = pkgs.runCommand "skill-lint-passing-fixture-check" { } ''
    ${lib.getExe skillChecks.programs.skill-lint} ${./fixtures/skill-lint/passing/skills}
    touch "$out"
  '';

  # `lib.mkPreferencesCheck` against the standalone active-skills, user, and
  # project preference fixtures.
  skill-preferences-valid-fixture = self.lib.mkPreferencesCheck {
    inherit pkgs;
    name = "skill-preferences-valid-fixture";
    skillsDir = ./fixtures/skill-preferences/active-skills;
    projectDir = ./fixtures/skill-preferences/project;
    userSkillsDir = ./fixtures/skill-preferences/user-skills;
  };

  # Which checks each settings fixture gets: the settings fixture's
  # `skills-dir` and `[layout] enable = false` leave it description and lint
  # on pack/; `[description] enable = false` leaves layout and lint; a
  # repository without a skills folder gets no check; and one whose skills
  # folder holds only a .gitkeep gets all three, which fail.
  skill-checks-settings =
    let
      names = root: builtins.attrNames (skillChecks.forRepository root).checks;
      got = {
        settings = names ./fixtures/examples/example-skill-checks-settings;
        description-off = names ./fixtures/examples/example-skill-checks-description-off;
        no-skills-folder = names ./fixtures/examples/example-source-dir;
        empty-skills-folder = names ./fixtures/examples/example-skill-checks-empty;
      };
    in
    mkEvalCheck {
      name = "skill-checks-settings";
      cond =
        got == {
          settings = [
            "skill-description"
            "skill-lint"
          ];
          description-off = [
            "skill-layout"
            "skill-lint"
          ];
          no-skills-folder = [ ];
          empty-skills-folder = [
            "skill-description"
            "skill-layout"
            "skill-lint"
          ];
        }
        && skillCheckFixtures.settings.settings.skills-dir == "pack";
      msg = "skill-checks-settings: the fixtures got these checks: " + builtins.toJSON got;
    };
  skill-checks-settings-description = skillCheckFixtures.settings.checks.skill-description;

  # A misspelled setting, or a setting of the wrong type, in
  # skill-checks.toml fails evaluation rather than being left out or read
  # some other way.
  skill-checks-bad-settings =
    let
      fails =
        root: !(builtins.tryEval (builtins.deepSeq (skillChecks.forRepository root).settings true)).success;
    in
    mkEvalCheck {
      name = "skill-checks-bad-settings";
      cond =
        fails ./fixtures/examples/example-skill-checks-typo
        && fails ./fixtures/examples/example-skill-checks-wrong-type;
      msg =
        "skill-checks-bad-settings: `trigger-frist`, or `enable = \"no\"`, in skill-checks.toml "
        + "evaluated without an error";
    };

  # ──────────────────────────────────────────────────────────────
  # Directory layout packaging (`harness/`, `model-tiers/`), independent
  # Nix `meta.description` / `meta.longDescription`, and startup
  # token budget checks.
  # ──────────────────────────────────────────────────────────────

  example-skill-layered = mkBatsCheck {
    name = "example-skill-layered";
    extraInputs = [
      pkgs.jq
      pkgs.yq-go
    ];
    env = {
      LAYERED_ROOT = "${
        fixtureLayered.packages.${system}.default
      }/share/agent-skills/example-skill-layered";
      PLAIN_ROOT = "${skill}/share/agent-skills/example-skill";
    };
  };

  skill-meta-description =
    let
      layered = fixtureLayered.packages.${system}.default;
      alphaMeta = fixtureAllMeta.packages.${system}."agent-skill-alpha";
      betaMeta = fixtureAllMeta.packages.${system}."agent-skill-beta";
      unknownDescFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkAllSkillsFlake {
              inherit nixpkgs;
              namespaceFn = _: "";
              skillsDir = ./fixtures/examples/example-skills-dir;
              name = "unknown-desc";
              descriptions = {
                no-such-skill = "boom";
              };
            }).packages.${system}
            true
        )).success;
      unknownLongDescFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkAllSkillsFlake {
              inherit nixpkgs;
              namespaceFn = _: "";
              skillsDir = ./fixtures/examples/example-skills-dir;
              name = "unknown-long-desc";
              longDescriptions = {
                no-such-skill = "boom";
              };
            }).packages.${system}
            true
        )).success;
    in
    mkEvalCheck {
      name = "skill-meta-description";
      cond =
        layered.meta.description == "Rich human-facing Nix meta description for example-skill-layered."
        &&
          layered.meta.longDescription
          == "Extended Nix metadata description kept out of SKILL.md frontmatter."
        && alphaMeta.meta.description == "Rich human-facing Nix meta description for alpha."
        && alphaMeta.meta.longDescription == "Extended Nix metadata description for alpha."
        && betaMeta.meta.description == "Claude Code skill: beta"
        && !(betaMeta.meta ? longDescription)
        && unknownDescFails
        && unknownLongDescFails;
      msg = "skill-meta-description: Nix meta.description / meta.longDescription contract failed";
    };

  skill-budget-check = mkBatsCheck {
    name = "skill-budget-check";
    extraInputs = [ pkgs.jq ];
    env = {
      SKILL_BUDGET_CHECK = lib.getExe self.packages.${system}.skill-budget-check;
      ALL_SKILLS_ENV = "${allSkills}";
    };
  };

  skill-budget-check-drv = self.lib.mkBudgetCheck {
    inherit pkgs;
    name = "fixture-all-budget";
    skills = allSkills;
  };

  # Flake lock deduplication check: positive and negative bats cases and
  # verification of agent-skills-nix's own flake.lock.
  skill-lock-check = mkBatsCheck {
    name = "skill-lock-check";
    extraInputs = [ pkgs.jq ];
    env = {
      SKILL_LOCK_CHECK = lib.getExe self.packages.${system}.skill-lock-check;
      REPO_FLAKE_LOCK = ../flake.lock;
    };
  };

  skill-lock-check-self = self.lib.mkSkillLockCheck {
    inherit pkgs;
    name = "agent-skills-nix-skill-lock";
    lockFile = ../flake.lock;
  };

  # Home Manager `skills-catalog` module: eval checks (disabled + enabled),
  # Rust unit/integration test suite (via buildRustPackage checkPhase), and
  # end-to-end direnv stdlib hook verification.
  home-manager-skills-catalog-disabled =
    let
      eval = nixpkgs.lib.evalModules {
        specialArgs.lib = mockHomeManagerLib;
        modules = [
          mockHomeManager
          self.homeManagerModules.skills-catalog
          {
            _module.args.pkgs = pkgs;
            programs.agent-skills-nix.catalog.enable = false;
          }
        ];
      };
    in
    mkEvalCheck {
      name = "home-manager-skills-catalog-disabled";
      cond =
        !(eval.config.xdg.dataFile ? "agent-skills-catalog")
        && eval.config.programs.direnv.stdlib == ""
        && eval.config.home.packages == [ ];
      msg = "home-manager-skills-catalog-disabled: disabled module must not set xdg.dataFile, direnv.stdlib, or home.packages";
    };

  home-manager-skills-catalog-enabled =
    let
      eval = nixpkgs.lib.evalModules {
        specialArgs.lib = mockHomeManagerLib;
        modules = [
          mockHomeManager
          self.homeManagerModules.skills-catalog
          {
            _module.args.pkgs = pkgs;
            programs.agent-skills-nix.catalog = {
              enable = true;
              catalog = mockSkillsCatalog;
            };
          }
        ];
      };
      stdlib = eval.config.programs.direnv.stdlib;
    in
    mkEvalCheck {
      name = "home-manager-skills-catalog-enabled";
      cond =
        eval.config.xdg.dataFile."agent-skills-catalog".source == mockSkillsCatalog
        && lib.hasInfix "use_skills()" stdlib
        && lib.hasInfix "use_flake()" stdlib
        && lib.hasInfix "/bin/agent-skills-catalog-reconcile" stdlib
        && builtins.length eval.config.home.packages == 1;
      msg = "home-manager-skills-catalog-enabled: enabled module must install catalog, package reconciler, and wire direnv stdlib";
    };

  home-manager-skills-catalog-copy-mode =
    let
      eval = nixpkgs.lib.evalModules {
        specialArgs.lib = mockHomeManagerLib;
        modules = [
          mockHomeManager
          self.homeManagerModules.skills-catalog
          {
            _module.args.pkgs = pkgs;
            programs.agent-skills-nix.catalog = {
              enable = true;
              catalog = mockSkillsCatalog;
              installMode = "copy";
            };
          }
        ];
      };
      stdlib = eval.config.programs.direnv.stdlib;
    in
    mkEvalCheck {
      name = "home-manager-skills-catalog-copy-mode";
      cond =
        lib.hasInfix "AGENT_SKILLS_INSTALL_MODE:-copy" stdlib
        && lib.hasInfix ''--mode "$install_mode"'' stdlib;
      msg = "home-manager-skills-catalog-copy-mode: installMode = \"copy\" must configure direnv stdlib to invoke reconciler with copy mode";
    };

  # Builds the Rust reconciler and runs its unit + integration test suite.
  skills-catalog-reconcile = self.packages.${system}.skills-catalog-reconcile;

  # Verifies the evaluated Home Manager `programs.direnv.stdlib` snippet wraps
  # `use_flake` idempotently (no infinite recursion when sourced twice) and
  # reconciles `.agents/skills/` via the compiled Rust binary.
  skills-catalog-direnv-stdlib =
    let
      eval = nixpkgs.lib.evalModules {
        specialArgs.lib = mockHomeManagerLib;
        modules = [
          mockHomeManager
          self.homeManagerModules.skills-catalog
          {
            _module.args.pkgs = pkgs;
            programs.agent-skills-nix.catalog = {
              enable = true;
              catalog = mockSkillsCatalog;
            };
          }
        ];
      };
      direnvStdlibFile = pkgs.writeText "direnv-stdlib-skills-catalog.sh" eval.config.programs.direnv.stdlib;
    in
    pkgs.runCommand "skills-catalog-direnv-stdlib-check"
      {
        nativeBuildInputs = [ pkgs.coreutils ];
        DIRENV_STDLIB_FILE = "${direnvStdlibFile}";
        DEVSHELL_HINT_FILE = "${../lib/bash/devshell-skills-hint.sh}";
        MOCK_CATALOG = "${mockSkillsCatalog}";
        MANIFEST_FILE = "${./fixtures/skills-catalog/skills.yaml}";
        EXPECTED_ALPHA_TARGET = mockSkillsCatalogAlphaPath;
      }
      ''
        bash ${./unit/skills-catalog-direnv-stdlib.sh}
        touch "$out"
      '';

  # Verifies `installMode = "copy"` materializes managed workspace-confined
  # directories through the evaluated Home Manager direnv stdlib hook.
  skills-catalog-direnv-copy-mode =
    let
      eval = nixpkgs.lib.evalModules {
        specialArgs.lib = mockHomeManagerLib;
        modules = [
          mockHomeManager
          self.homeManagerModules.skills-catalog
          {
            _module.args.pkgs = pkgs;
            programs.agent-skills-nix.catalog = {
              enable = true;
              catalog = mockSkillsCatalog;
              installMode = "copy";
            };
          }
        ];
      };
      direnvStdlibFile = pkgs.writeText "direnv-stdlib-skills-catalog-copy.sh" eval.config.programs.direnv.stdlib;
    in
    pkgs.runCommand "skills-catalog-direnv-copy-mode-check"
      {
        nativeBuildInputs = [
          pkgs.coreutils
          pkgs.jq
        ];
        DIRENV_STDLIB_FILE = "${direnvStdlibFile}";
        MOCK_CATALOG = "${mockSkillsCatalog}";
        MANIFEST_FILE = "${./fixtures/skills-catalog/skills.yaml}";
        EXPECTED_ALPHA_TARGET = mockSkillsCatalogAlphaPath;
      }
      ''
        bash ${./unit/skills-catalog-direnv-copy-mode.sh}
        touch "$out"
      '';

  # ──────────────────────────────────────────────────────────────
  # `.agents/skills.yaml` JSON Schema 2020-12 validation.
  # ──────────────────────────────────────────────────────────────

  # Validates this repository's `.agents/skills.yaml` against the versioned
  # JSON Schema 2020-12 offline via `check-jsonschema`.
  skills-manifest-schema-self = self.lib.mkSkillsManifestCheck {
    inherit pkgs;
    name = "agent-skills-nix-skills-manifest-schema";
    manifestFile = ../.agents/skills.yaml;
  };

  # Validates valid `.agents/skills.yaml` fixtures, rejects malformed fixtures,
  # checks JSON Schema 2020-12 metaschema compliance offline, and verifies
  # `"deprecated": true` retiring-key behavior.
  skills-manifest-schema-fixtures = mkBatsCheck {
    name = "skills-manifest-schema";
    extraInputs = [
      pkgs.check-jsonschema
      pkgs.jq
    ];
    env = {
      SCHEMA_FILE = "${self.lib.schemas.skillsManifest}";
      REPO_SKILLS_YAML = "${../.agents/skills.yaml}";
      FIXTURES_DIR = "${./fixtures/skills-manifest-schema}";
    };
  };

  # ──────────────────────────────────────────────────────────────
  # Pure-nixpkgs `lib.mkSkillRepoFlake`, `templates.default`, and
  # mechanical skill checks.
  # ──────────────────────────────────────────────────────────────

  # Evaluates `lib.mkSkillRepoFlake` on the passing fixture repo, verifies
  # `agent-skills-nixpkgs` aggregation compatibility, `formatter`, `apps`,
  # `devShells`, default/custom `checkFragments` (`passthru.checkFragments` on
  # per-skill drvs and `passthru.checkFragmentsBySkill` on aggregates),
  # `devFlake` merge (both attrset and function forms), and per-check disable
  # toggles.
  mk-skill-repo-flake-contract =
    let
      passingRepo = self.lib.mkSkillRepoFlake {
        inherit nixpkgs;
        src = ./fixtures/mechanical-checks/passing;
        owner = "acme";
        name = "agent-skills-acme-passing-all";
        extraFiles = [ "companion.md" ];
      };
      aggregated = self.lib.mkAggregateSkillsFlake {
        inherit nixpkgs;
        name = "test-agg-compat";
        sources = [ { source = passingRepo; } ];
      };
      customFragments = {
        good-skill = ./fixtures/check-fragments/repo/good-skill/check-fragments.yaml;
      };
      devExtraFragment = ./fixtures/check-fragments/repo/dev-extra.yaml;
      withDevFlakeAttr = self.lib.mkSkillRepoFlake {
        inherit nixpkgs;
        src = ./fixtures/mechanical-checks/passing;
        owner = "acme";
        name = "agent-skills-acme-passing-all";
        extraFiles = [ "companion.md" ];
        checkFragments = customFragments;
        devFlake = {
          devShells.${system}.citena = pkgs.mkShellNoCC { };
          checks.${system}.custom-dev = pkgs.runCommand "custom-dev-check" { } "touch $out";
          checkFragments = {
            from-dev = devExtraFragment;
          };
        };
      };
      withDevFlakeFn = self.lib.mkSkillRepoFlake {
        inherit nixpkgs;
        src = ./fixtures/mechanical-checks/passing;
        owner = "acme";
        name = "agent-skills-acme-passing-all";
        extraFiles = [ "companion.md" ];
        devFlake =
          { packages, ... }:
          {
            checkFragments.good-skill = customFragments.good-skill;
            checks.${system}.saw-packages = pkgs.runCommand "saw-packages" { } ''
              test -d ${packages.${system}.default}/share/agent-skills/good-skill
              touch "$out"
            '';
          };
      };
      withDevFlakeDefaultFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkSkillRepoFlake {
              inherit nixpkgs;
              src = ./fixtures/mechanical-checks/passing;
              owner = "acme";
              name = "agent-skills-acme-passing-all";
              devFlake = {
                checkFragments = {
                  default = devExtraFragment;
                };
              };
            }).checkFragments
            true
        )).success;
      toggledOff = self.lib.mkSkillRepoFlake {
        inherit nixpkgs;
        src = ./fixtures/mechanical-checks/passing;
        owner = "acme";
        formatter = false;
        apps = false;
        devShell = false;
        checks = {
          packages = false;
          shippedLinks.enable = false;
          skillBudget.enable = false;
          shippedScripts.enable = false;
          publicLeak.enable = false;
        };
      };
      pPkgs = passingRepo.packages.${system};
      pChecks = passingRepo.checks.${system};
      devAttrPkgs = withDevFlakeAttr.packages.${system};
      devFnPkgs = withDevFlakeFn.packages.${system};
    in
    mkEvalCheck {
      name = "mk-skill-repo-flake-contract";
      cond =
        (pPkgs ? "agent-skill-acme-good-skill")
        && (pPkgs ? "agent-skills-acme-passing-all")
        && (pPkgs ? "default")
        && (passingRepo.bySkillName.${system} ? "good-skill")
        && (aggregated.packages.${system} ? "agent-skill-acme-good-skill")
        && (passingRepo.apps.${system} ? "default")
        && (passingRepo.apps.${system} ? "preview")
        && (passingRepo.apps.${system} ? "install")
        && lib.isDerivation passingRepo.formatter.${system}
        && (passingRepo.devShells.${system} ? "default")
        && (pChecks ? "skill-shipped-links")
        && (pChecks ? "skill-budget")
        && (pChecks ? "skill-scripts")
        && (pChecks ? "skill-public-leak")
        && (pChecks ? "formatting")
        && (
          builtins.attrNames passingRepo == [
            "apps"
            "bySkillName"
            "checkFragments"
            "checks"
            "devShells"
            "formatter"
            "packages"
          ]
        )
        && (passingRepo.checkFragments == { })
        && !(pPkgs."agent-skill-acme-good-skill".passthru ? checkFragments)
        && !(pPkgs."agent-skill-acme-good-skill".passthru ? checkFragmentsBySkill)
        && !(pPkgs.default.passthru ? checkFragments)
        && !(pPkgs.default.passthru ? checkFragmentsBySkill)
        && (
          withDevFlakeAttr.checkFragments == (
            customFragments
            // {
              from-dev = devExtraFragment;
            }
          )
        )
        && (devAttrPkgs."agent-skill-acme-good-skill".passthru.checkFragments == customFragments.good-skill)
        && (
          withDevFlakeAttr.bySkillName.${system}.good-skill.passthru.checkFragments
          == customFragments.good-skill
        )
        && !(devAttrPkgs.default.passthru ? checkFragments)
        && (devAttrPkgs.default.passthru.checkFragmentsBySkill == customFragments)
        && !(devAttrPkgs."agent-skills-acme-passing-all".passthru ? checkFragments)
        && (devAttrPkgs."agent-skills-acme-passing-all".passthru.checkFragmentsBySkill == customFragments)
        && (devFnPkgs."agent-skill-acme-good-skill".passthru.checkFragments == customFragments.good-skill)
        && !(devFnPkgs.default.passthru ? checkFragments)
        && (devFnPkgs.default.passthru.checkFragmentsBySkill == customFragments)
        && withDevFlakeDefaultFails
        && (withDevFlakeAttr.devShells.${system} ? "citena")
        && (withDevFlakeAttr.devShells.${system} ? "default")
        && (withDevFlakeAttr.checks.${system} ? "custom-dev")
        && (withDevFlakeFn.checks.${system} ? "saw-packages")
        && !(toggledOff ? formatter)
        && !(toggledOff ? apps)
        && !(toggledOff ? devShells)
        && (toggledOff.checks.${system} == { });
      msg = "mk-skill-repo-flake-contract: builder outputs, aggregation compat, devFlake merge, checkFragments, or check toggles failed";
    };

  # Verifies singular `passthru.checkFragments` on single-skill derivations and
  # lossless plural `passthru.checkFragmentsBySkill` on all multi-skill
  # derivations (`mkSkillsEnv`, `mkCombination`, `mkAllSkillsFlake`,
  # `mkSkillRepoFlake`, `mkAggregateSkillsFlake`, and prefixed `withNamePrefix`
  # envs), plus fail-closed rejection of legacy root/`default` catalogs.
  check-fragments-passthru =
    let
      checkFragmentsLib = import ../lib/check-fragments.nix { inherit lib; };
      multiDir = ./fixtures/check-fragments/multi;
      alphaCf = ./fixtures/check-fragments/multi/alpha/check-fragments.yaml;
      betaCf = ./fixtures/check-fragments/multi/beta/check-fragments.yaml;
      altCf = ./fixtures/check-fragments/repo/dev-extra.yaml;
      discovered = self.lib.discoverCheckFragments multiDir;

      # 1. `mkSkillFlake`: static path, per-system `pkgs -> drv`, and absent.
      singleStatic = self.lib.mkSkillFlake {
        inherit nixpkgs;
        namespaceFn = _: "";
        skillName = "example-skill";
        src = ./fixtures/examples/example-skill;
        checkFragments = alphaCf;
      };
      singlePerSystem = self.lib.mkSkillFlake {
        inherit nixpkgs;
        namespaceFn = _: "";
        skillName = "example-skill";
        src = ./fixtures/examples/example-skill;
        checkFragments = p: p.writeText "generated-check-fragments.yaml" (builtins.readFile alphaCf);
      };
      singleNone = self.lib.mkSkillFlake {
        inherit nixpkgs;
        namespaceFn = _: "";
        skillName = "example-skill";
        src = ./fixtures/examples/example-skill;
      };
      singleStaticDrv = singleStatic.packages.${system}.default;
      singlePerSystemDrv = singlePerSystem.packages.${system}.default;
      singleNoneDrv = singleNone.packages.${system}.default;

      # 2. `mkAllSkillsFlake`: discovered map, single per-skill, two distinct
      #    per-skill, none, and `renameFn` effective-name keying.
      allDiscovered = self.lib.mkAllSkillsFlake {
        inherit nixpkgs;
        namespaceFn = _: "";
        skillsDir = ./fixtures/examples/example-skills-dir;
        name = "all-discovered";
        checkFragments = discovered;
      };
      allOnePerSkill = self.lib.mkAllSkillsFlake {
        inherit nixpkgs;
        namespaceFn = _: "";
        skillsDir = ./fixtures/examples/example-skills-dir;
        name = "all-one-per-skill";
        checkFragments = {
          alpha = alphaCf;
        };
      };
      allTwoDistinct = self.lib.mkAllSkillsFlake {
        inherit nixpkgs;
        namespaceFn = _: "";
        skillsDir = ./fixtures/examples/example-skills-dir;
        name = "all-two-distinct";
        checkFragments = {
          alpha = alphaCf;
          beta = betaCf;
        };
      };
      allNone = self.lib.mkAllSkillsFlake {
        inherit nixpkgs;
        namespaceFn = _: "";
        skillsDir = ./fixtures/examples/example-skills-dir;
        name = "all-none";
      };
      allRenamed = self.lib.mkAllSkillsFlake {
        inherit nixpkgs;
        namespaceFn = _: "";
        skillsDir = ./fixtures/examples/example-skills-dir;
        name = "all-renamed";
        renameFn = ctx: "renamed-${ctx.name}";
        checkFragments = {
          alpha = alphaCf;
          beta = betaCf;
        };
      };

      # 3. `withNamePrefix` (single + env) and `mkSkillsEnv` (lossless, explicit,
      #    nested `checkFragmentsBySkill`, and empty).
      prefixedSingle = self.lib.withNamePrefix {
        inherit pkgs;
        namePrefix = "px";
        skill = singleStaticDrv;
      };
      prefixedEnv = self.lib.withNamePrefix {
        inherit pkgs;
        namePrefix = "px";
        skill = allDiscovered.packages.${system}.default;
      };
      prefixedEnvExtraOnly = self.lib.withNamePrefix {
        inherit pkgs;
        namePrefix = "px";
        skill = self.lib.mkSkillsEnv {
          inherit pkgs;
          name = "env-extra-only";
          skills = [
            allNone.bySkillName.${system}.alpha
            allNone.bySkillName.${system}.beta
          ];
          checkFragmentsBySkill = {
            alpha = alphaCf;
            beta = betaCf;
          };
        };
      };
      envTwoDistinct = self.lib.mkSkillsEnv {
        inherit pkgs;
        name = "env-two-distinct";
        skills = [
          allTwoDistinct.bySkillName.${system}.alpha
          allTwoDistinct.bySkillName.${system}.beta
        ];
      };
      envExplicitMerge = self.lib.mkSkillsEnv {
        inherit pkgs;
        name = "env-explicit-merge";
        skills = [
          allOnePerSkill.bySkillName.${system}.alpha
          allOnePerSkill.bySkillName.${system}.beta
        ];
        checkFragmentsBySkill = {
          alpha = alphaCf;
          beta = betaCf;
        };
      };
      envNestedDrv = allNone.bySkillName.${system}.alpha.overrideAttrs (old: {
        passthru = (old.passthru or { }) // {
          checkFragmentsBySkill = {
            alpha = alphaCf;
          };
        };
      });
      envWithNested = self.lib.mkSkillsEnv {
        inherit pkgs;
        name = "env-nested";
        skills = [
          envNestedDrv
          allTwoDistinct.bySkillName.${system}.beta
        ];
      };
      envEmpty = self.lib.mkSkillsEnv {
        inherit pkgs;
        name = "env-empty";
        skills = [
          allNone.bySkillName.${system}.alpha
          allNone.bySkillName.${system}.beta
        ];
      };

      # 4. `mkAggregateSkillsFlake` (verbatim + prefixed + local base) and
      #    `mkCombination` (multi-skill lossless + explicit + per-system fn).
      aggWithCf = self.lib.mkAggregateSkillsFlake {
        inherit nixpkgs;
        namespaceFn = _: "";
        name = "agg-cf";
        skillsDir = ./fixtures/examples/example-skills-dir;
        checkFragments = discovered;
        sources = [
          {
            source = singleStatic;
            prefix = "up";
          }
        ];
      };
      comboAuto = self.lib.mkCombination {
        inherit nixpkgs;
        name = "combo-cf-auto";
        sources = [
          { source = allTwoDistinct; }
          {
            source = singleStatic;
            prefix = "cx";
          }
        ];
      };
      comboExplicit = self.lib.mkCombination {
        inherit nixpkgs;
        name = "combo-cf-explicit";
        sources = [ { source = allNone; } ];
        checkFragmentsBySkill = {
          alpha = alphaCf;
          beta = p: p.writeText "combo-beta.yaml" (builtins.readFile betaCf);
        };
      };
      comboAutoBySkill = comboAuto.env.${system}.passthru.checkFragmentsBySkill;
      comboExplicitBySkill = comboExplicit.env.${system}.passthru.checkFragmentsBySkill;

      # 5. Fail-closed error cases.
      legacyRootDirFails =
        !(builtins.tryEval (
          builtins.deepSeq (self.lib.discoverCheckFragments ./fixtures/check-fragments/legacy-root) true
        )).success;
      legacyDefaultDirFails =
        !(builtins.tryEval (
          builtins.deepSeq (self.lib.discoverCheckFragments ./fixtures/check-fragments/legacy-default-dir) true
        )).success;
      allDefaultKeyFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkAllSkillsFlake {
              inherit nixpkgs;
              namespaceFn = _: "";
              skillsDir = ./fixtures/examples/example-skills-dir;
              name = "default-key-cf";
              checkFragments = {
                default = alphaCf;
              };
            }).checkFragments
            true
        )).success;
      allSingleSourceFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkAllSkillsFlake {
              inherit nixpkgs;
              namespaceFn = _: "";
              skillsDir = ./fixtures/examples/example-skills-dir;
              name = "single-source-cf";
              checkFragments = alphaCf;
            }).checkFragments
            true
        )).success;
      unknownSkillFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkAllSkillsFlake {
              inherit nixpkgs;
              namespaceFn = _: "";
              skillsDir = ./fixtures/examples/example-skills-dir;
              name = "unknown-cf";
              checkFragments = {
                no-such-skill = alphaCf;
              };
            }).packages.${system}
            true
        )).success;
      invalidValueFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkAllSkillsFlake {
              inherit nixpkgs;
              namespaceFn = _: "";
              skillsDir = ./fixtures/examples/example-skills-dir;
              name = "invalid-cf";
              checkFragments = {
                alpha = 42;
              };
            }).packages.${system}
            true
        )).success;
      invalidSingleFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkSkillFlake {
              inherit nixpkgs;
              namespaceFn = _: "";
              skillName = "example-skill";
              src = ./fixtures/examples/example-skill;
              checkFragments = {
                not-a-source = true;
              };
            }).packages.${system}.default.passthru
            true
        )).success;
      aggWithoutSkillsDirFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkAggregateSkillsFlake {
              inherit nixpkgs;
              name = "agg-cf-no-dir";
              sources = [ { source = singleStatic; } ];
              checkFragments = {
                example-skill = alphaCf;
              };
            }).packages.${system}
            true
        )).success;
      invalidEnvListFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkSkillsEnv {
              inherit pkgs;
              name = "env-invalid-list";
              skills = [ singleNoneDrv ];
              checkFragmentsBySkill = [ alphaCf ];
            }).passthru
            true
        )).success;
      invalidEnvDefaultFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkSkillsEnv {
              inherit pkgs;
              name = "env-invalid-default";
              skills = [ singleNoneDrv ];
              checkFragmentsBySkill = {
                default = alphaCf;
              };
            }).passthru
            true
        )).success;
      invalidEnvUnknownFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkSkillsEnv {
              inherit pkgs;
              name = "env-invalid-unknown";
              skills = [ singleNoneDrv ];
              checkFragmentsBySkill = {
                other-skill = alphaCf;
              };
            }).passthru
            true
        )).success;
      conflictingEnvFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkSkillsEnv {
              inherit pkgs;
              name = "env-conflict";
              skills = [ allTwoDistinct.bySkillName.${system}.alpha ];
              checkFragmentsBySkill = {
                alpha = altCf;
              };
            }).passthru
            true
        )).success;
      comboDefaultKeyFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkCombination {
              inherit nixpkgs;
              name = "combo-default-key";
              sources = [ { source = allNone; } ];
              checkFragmentsBySkill = {
                default = alphaCf;
              };
            }).env.${system}.passthru
            true
        )).success;
      comboSingleSourceFails =
        !(builtins.tryEval (
          builtins.deepSeq
            (self.lib.mkCombination {
              inherit nixpkgs;
              name = "combo-single-source";
              sources = [ { source = allNone; } ];
              checkFragmentsBySkill = alphaCf;
            }).env.${system}.passthru
            true
        )).success;

      expectedLibExports = [
        "assertValidOrNull"
        "assertValidSource"
        "collectFromMembers"
        "discoverCheckFragments"
        "isSource"
        "mergeBySkillMaps"
        "normalizeMap"
        "passthroughAttrs"
        "passthroughBySkillAttrs"
        "prefixBySkillMap"
        "resolveEntry"
        "validateBySkillMap"
      ];
    in
    mkEvalCheck {
      name = "check-fragments-passthru";
      cond =
        # Exact `lib/check-fragments.nix` export surface (lossy merger removed)
        builtins.attrNames checkFragmentsLib == expectedLibExports
        # `discoverCheckFragments` shape
        &&
          discovered == {
            alpha = alphaCf;
            beta = betaCf;
          }
        # `mkSkillFlake` (singular only)
        && singleStaticDrv.passthru.checkFragments == alphaCf
        && singleStatic.packages.${system}."agent-skill-example-skill".passthru.checkFragments == alphaCf
        && !(singleStaticDrv.passthru ? checkFragmentsBySkill)
        && lib.isDerivation singlePerSystemDrv.passthru.checkFragments
        && !(singlePerSystemDrv.passthru ? checkFragmentsBySkill)
        && !(singleNoneDrv.passthru ? checkFragments)
        && !(singleNoneDrv.passthru ? checkFragmentsBySkill)
        # `mkAllSkillsFlake` (singular on per-skill, lossless plural on aggregate)
        && allDiscovered.checkFragments == discovered
        && allDiscovered.packages.${system}."agent-skill-alpha".passthru.checkFragments == alphaCf
        && allDiscovered.packages.${system}."agent-skill-beta".passthru.checkFragments == betaCf
        && !(allDiscovered.packages.${system}."agent-skill-alpha".passthru ? checkFragmentsBySkill)
        && allDiscovered.bySkillName.${system}.alpha.passthru.checkFragments == alphaCf
        && !(allDiscovered.packages.${system}.default.passthru ? checkFragments)
        && allDiscovered.packages.${system}.default.passthru.checkFragmentsBySkill == discovered
        && !(allDiscovered.packages.${system}.all-discovered.passthru ? checkFragments)
        && allDiscovered.packages.${system}.all-discovered.passthru.checkFragmentsBySkill == discovered
        && allOnePerSkill.packages.${system}."agent-skill-alpha".passthru.checkFragments == alphaCf
        && !(allOnePerSkill.packages.${system}."agent-skill-beta".passthru ? checkFragments)
        && !(allOnePerSkill.packages.${system}.default.passthru ? checkFragments)
        &&
          allOnePerSkill.packages.${system}.default.passthru.checkFragmentsBySkill == {
            alpha = alphaCf;
          }
        && allTwoDistinct.packages.${system}."agent-skill-alpha".passthru.checkFragments == alphaCf
        && allTwoDistinct.packages.${system}."agent-skill-beta".passthru.checkFragments == betaCf
        && !(allTwoDistinct.packages.${system}.default.passthru ? checkFragments)
        && allTwoDistinct.packages.${system}.default.passthru.checkFragmentsBySkill == discovered
        && !(allNone.packages.${system}.default.passthru ? checkFragments)
        && !(allNone.packages.${system}.default.passthru ? checkFragmentsBySkill)
        && allRenamed.bySkillName.${system}."renamed-alpha".passthru.checkFragments == alphaCf
        && allRenamed.bySkillName.${system}."renamed-beta".passthru.checkFragments == betaCf
        && !(allRenamed.packages.${system}.default.passthru ? checkFragments)
        &&
          allRenamed.packages.${system}.default.passthru.checkFragmentsBySkill == {
            renamed-alpha = alphaCf;
            renamed-beta = betaCf;
          }
        # `withNamePrefix` + `mkSkillsEnv`
        && prefixedSingle.passthru.checkFragments == alphaCf
        && !(prefixedSingle.passthru ? checkFragmentsBySkill)
        && !(prefixedEnv.passthru ? checkFragments)
        &&
          prefixedEnv.passthru.checkFragmentsBySkill == {
            px-alpha = alphaCf;
            px-beta = betaCf;
          }
        && (lib.all (m: m.drv.passthru ? checkFragments) prefixedEnv.passthru.flakeSkillsEnv)
        && !(prefixedEnvExtraOnly.passthru ? checkFragments)
        &&
          prefixedEnvExtraOnly.passthru.checkFragmentsBySkill == {
            px-alpha = alphaCf;
            px-beta = betaCf;
          }
        && !(envTwoDistinct.passthru ? checkFragments)
        && envTwoDistinct.passthru.checkFragmentsBySkill == discovered
        && !(envExplicitMerge.passthru ? checkFragments)
        && envExplicitMerge.passthru.checkFragmentsBySkill == discovered
        && !(envWithNested.passthru ? checkFragments)
        && envWithNested.passthru.checkFragmentsBySkill == discovered
        && !(envEmpty.passthru ? checkFragments)
        && !(envEmpty.passthru ? checkFragmentsBySkill)
        # `mkAggregateSkillsFlake` + `mkCombination`
        && aggWithCf.packages.${system}."agent-skill-up-example-skill".passthru.checkFragments == alphaCf
        && aggWithCf.packages.${system}."agent-skill-alpha".passthru.checkFragments == alphaCf
        && aggWithCf.packages.${system}."agent-skill-beta".passthru.checkFragments == betaCf
        && !(aggWithCf.packages.${system}.default.passthru ? checkFragments)
        && aggWithCf.packages.${system}.default.passthru.checkFragmentsBySkill == discovered
        && comboAuto.packages.${system}."agent-skill-alpha".passthru.checkFragments == alphaCf
        && comboAuto.packages.${system}."agent-skill-beta".passthru.checkFragments == betaCf
        && comboAuto.packages.${system}."agent-skill-cx-example-skill".passthru.checkFragments == alphaCf
        && !(comboAuto.env.${system}.passthru ? checkFragments)
        &&
          comboAutoBySkill == {
            alpha = alphaCf;
            beta = betaCf;
            cx-example-skill = alphaCf;
          }
        && !(comboExplicit.env.${system}.passthru ? checkFragments)
        && comboExplicitBySkill.alpha == alphaCf
        && lib.isDerivation comboExplicitBySkill.beta
        # Nix string context preserved on every resolved entry
        && builtins.hasContext "${singleStaticDrv.passthru.checkFragments}"
        && builtins.hasContext "${singlePerSystemDrv.passthru.checkFragments}"
        && builtins.hasContext "${comboAutoBySkill.alpha}"
        && builtins.hasContext "${comboAutoBySkill.beta}"
        && builtins.hasContext "${comboAutoBySkill.cx-example-skill}"
        && builtins.hasContext "${comboExplicitBySkill.beta}"
        # Fail-closed validation
        && legacyRootDirFails
        && legacyDefaultDirFails
        && allDefaultKeyFails
        && allSingleSourceFails
        && unknownSkillFails
        && invalidValueFails
        && invalidSingleFails
        && aggWithoutSkillsDirFails
        && invalidEnvListFails
        && invalidEnvDefaultFails
        && invalidEnvUnknownFails
        && conflictingEnvFails
        && comboDefaultKeyFails
        && comboSingleSourceFails;
      msg = "check-fragments-passthru: checkFragments / checkFragmentsBySkill contract failed";
    };

  # Builds every default check emitted by `lib.mkSkillRepoFlake` on the passing
  # fixture repository offline.
  mk-skill-repo-flake-passing-checks =
    let
      passingRepo = self.lib.mkSkillRepoFlake {
        inherit nixpkgs;
        src = ./fixtures/mechanical-checks/passing;
        owner = "acme";
        name = "agent-skills-acme-passing-all";
        extraFiles = [ "companion.md" ];
      };
      c = passingRepo.checks.${system};
    in
    pkgs.runCommand "mk-skill-repo-flake-passing-checks" { } ''
      test -e ${c.skill-shipped-links}
      test -e ${c.skill-budget}
      test -e ${c.skill-scripts}
      test -e ${c.skill-public-leak}
      test -e ${c.formatting}
      test -d ${c.default}/share/agent-skills/good-skill
      touch "$out"
    '';

  # Evaluates and builds `templates.default` (`templates/skill-repo/flake.nix`)
  # verifying that it declares ONLY `nixpkgs` and `agent-skills-nix` inputs and
  # that all emitted packages and checks build cleanly offline.
  templates-default-evaluates-and-builds =
    let
      tplFlake = import ../templates/skill-repo/flake.nix;
      inputNames = builtins.attrNames tplFlake.inputs;
      tplOut = tplFlake.outputs {
        self = ../templates/skill-repo;
        inherit nixpkgs;
        agent-skills-nix = self;
      };
      c = tplOut.checks.${system};
    in
    assert lib.assertMsg (
      self.templates.default.path == ../templates/skill-repo
    ) "templates.default.path must point to templates/skill-repo";
    assert lib.assertMsg
      (
        inputNames == [
          "agent-skills-nix"
          "nixpkgs"
        ]
      )
      "templates/skill-repo/flake.nix must declare only nixpkgs and agent-skills-nix inputs; got: ${builtins.toJSON inputNames}";
    assert lib.assertMsg (
      tplOut.packages.${system} ? "agent-skill-your-username-example-skill"
      &&
        builtins.attrNames tplOut == [
          "apps"
          "bySkillName"
          "checkFragments"
          "checks"
          "devShells"
          "formatter"
          "packages"
        ]
      && tplOut.checkFragments == { }
    ) "templates.default outputs missing expected package key or empty checkFragments";
    pkgs.runCommand "templates-default-evaluates-and-builds" { } ''
      test -e ${c.skill-shipped-links}
      test -e ${c.skill-budget}
      test -e ${c.skill-scripts}
      test -e ${c.skill-public-leak}
      test -e ${c.formatting}
      test -d ${c.default}/share/agent-skills/example-skill
      touch "$out"
    '';

  # Integration tests covering passing and failing fixtures for all four
  # pure-nixpkgs mechanical skill checks.
  mechanical-skill-checks =
    let
      passingRepo = self.lib.mkSkillRepoFlake {
        inherit nixpkgs;
        src = ./fixtures/mechanical-checks/passing;
        owner = "acme";
        name = "agent-skills-acme-passing-all";
        extraFiles = [ "companion.md" ];
      };
      failingLinksRepo = self.lib.mkAllSkillsFlake {
        inherit nixpkgs;
        skillsDir = ./fixtures/mechanical-checks/failing-links/skills;
        namespaceFn = _: "";
      };
      failingBudgetRepo = self.lib.mkAllSkillsFlake {
        inherit nixpkgs;
        skillsDir = ./fixtures/mechanical-checks/failing-budget/skills;
        namespaceFn = _: "";
      };
      failingLeakRepo = self.lib.mkAllSkillsFlake {
        inherit nixpkgs;
        skillsDir = ./fixtures/mechanical-checks/failing-leak/skills;
        namespaceFn = _: "";
      };
    in
    mkBatsCheck {
      name = "mechanical-skill-checks";
      extraInputs = [ pkgs.jq ];
      env = {
        SHIPPED_LINKS_CHECK = lib.getExe self.packages.${system}.skill-shipped-links-check;
        BUDGET_CHECK = lib.getExe self.packages.${system}.skill-budget-check;
        SCRIPTS_CHECK = lib.getExe self.packages.${system}.skill-scripts-check;
        PUBLIC_LEAK_CHECK = lib.getExe self.packages.${system}.skill-public-leak-check;
        PASSING_PKG = "${passingRepo.packages.${system}.default}";
        PASSING_SKILLS = "${./fixtures/mechanical-checks/passing/skills}";
        NO_SCRIPTS_SKILLS = "${./fixtures/mechanical-checks/no-scripts/skills}";
        FAILING_LINKS_PKG = "${failingLinksRepo.packages.${system}.default}";
        FAILING_BUDGET_PKG = "${failingBudgetRepo.packages.${system}.default}";
        FAILING_SCRIPTS_SKILLS = "${./fixtures/mechanical-checks/failing-scripts/skills}";
        FAILING_LEAK_PKG = "${failingLeakRepo.packages.${system}.default}";
      };
    };

  # Integration tests for `mkSkillRepoFlake` preview/install apps, formatter, and
  # devShell onboarding hint.
  mk-skill-repo-flake-apps-and-formatter =
    let
      passingRepo = self.lib.mkSkillRepoFlake {
        inherit nixpkgs;
        src = ./fixtures/mechanical-checks/passing;
        owner = "acme";
        name = "agent-skills-acme-passing-all";
        extraFiles = [ "companion.md" ];
      };
    in
    mkBatsCheck {
      name = "mk-skill-repo-flake";
      env = {
        PREVIEW_BIN = passingRepo.apps.${system}.preview.program;
        INSTALL_BIN = passingRepo.apps.${system}.install.program;
        FORMATTER_BIN = lib.getExe passingRepo.formatter.${system};
        PASSING_REPO_ROOT = "${./fixtures/mechanical-checks/passing}";
        DEVSHELL_HOOK = passingRepo.devShells.${system}.default.shellHook;
      };
    };

  # Pure evaluation check verifying that `lib.agentProfiles` projects
  # registry-backed harnesses from `inputs.agent-harness-specs.lib.registry`
  # without IFD while layering external harnesses (`cursor`), and that
  # `lib.resolveAgentProfile` accepts projected profiles and rejects unknown ones.
  agent-profiles-projected-from-harness-specs =
    let
      profiles = self.lib.agentProfiles;
      expected = {
        claude-code = {
          displayName = "Claude Code";
          personalSuffix = ".claude/skills";
          projectSuffix = ".agents/skills";
          projectLink = ".claude/skills";
          personalTakesPrecedence = true;
        };
        codex = {
          displayName = "OpenAI Codex CLI";
          personalSuffix = ".agents/skills";
          projectSuffix = ".agents/skills";
        };
        antigravity = {
          displayName = "Antigravity CLI";
          personalSuffix = ".gemini/antigravity-cli/skills";
          projectSuffix = ".agents/skills";
        };
        opencode = {
          displayName = "OpenCode";
          personalSuffix = ".config/opencode/skills";
          projectSuffix = ".opencode/skills";
        };
        cursor = {
          displayName = "Cursor";
          personalSuffix = ".cursor/skills";
          projectSuffix = ".cursor/skills";
        };
      };
      resolvedOpenCode = self.lib.resolveAgentProfile {
        inherit nixpkgs;
        agent = "opencode";
      };
      unknownAttempt = builtins.tryEval (
        builtins.deepSeq (self.lib.resolveAgentProfile {
          inherit nixpkgs;
          agent = "nonexistent-harness";
        }) true
      );
    in
    mkEvalCheck {
      name = "agent-profiles-projected-from-harness-specs";
      cond =
        profiles == expected && resolvedOpenCode == expected.opencode && unknownAttempt.success == false;
      msg =
        "agent-profiles-projected-from-harness-specs: unexpected lib.agentProfiles.\n"
        + "expected: ${builtins.toJSON expected}\n"
        + "got: ${builtins.toJSON profiles}";
    };

  # Pure evaluation check verifying IFD-free consumption of the refreshed
  # `agent-harness-specs` `dist/registry.json` projections: canonical
  # `{off, remind, review, block}` hook modes (with deprecated `deny` -> `block`
  # alias), `side_effect_profiles`, and per-harness `hook_capabilities`.
  harness-specs-projections-consumed =
    let
      hs = self.lib.harnessSpecs;
      expectedHookModes = [
        "off"
        "remind"
        "review"
        "block"
      ];
      expectedProfiles = [
        "exec"
        "meta"
        "network"
        "orchestration"
        "read_only"
        "workspace_mutate"
      ];
      expectedHarnesses = [
        "antigravity-cli"
        "claude-code"
        "codex"
        "grok-build"
        "opencode"
      ];
      sortedHookModes = lib.sort (a: b: a < b) hs.hookModes;
      allModeCapsPresent = lib.all (
        m:
        hs.hookModeCapabilities ? ${m}
        && builtins.isList hs.hookModeCapabilities.${m}.any_of_capabilities
        && builtins.isString hs.hookModeCapabilities.${m}.description
      ) expectedHookModes;
      allProfilesValid = lib.all (
        p:
        hs.sideEffectProfiles ? ${p}
        && builtins.isString hs.sideEffectProfiles.${p}.description
        && builtins.isList hs.sideEffectProfiles.${p}.tool_classes
        && lib.all (
          h:
          hs.sideEffectProfiles.${p}.by_harness ? ${h}
          && builtins.isList hs.sideEffectProfiles.${p}.by_harness.${h}
          && builtins.length hs.sideEffectProfiles.${p}.by_harness.${h} > 0
        ) expectedHarnesses
      ) expectedProfiles;
      allHookCapsCoverModes = lib.all (
        h:
        hs.hookCapabilities ? ${h}
        && builtins.length (builtins.attrNames hs.hookCapabilities.${h}) > 0
        && lib.all (
          ev:
          let
            entry = hs.hookCapabilities.${h}.${ev};
          in
          entry ? modes
          && lib.sort (a: b: a < b) (builtins.attrNames entry.modes) == sortedHookModes
          && lib.all (m: builtins.isBool entry.modes.${m}.supported) expectedHookModes
        ) (builtins.attrNames hs.hookCapabilities.${h})
      ) expectedHarnesses;
      unknownModeAttempt = builtins.tryEval (builtins.deepSeq (hs.normalizeHookMode "invalid-mode") true);
      unknownProfileAttempt = builtins.tryEval (
        builtins.deepSeq (hs.toolsForSideEffectProfile "claude-code" "nonexistent-profile") true
      );
      unknownHarnessAttempt = builtins.tryEval (
        builtins.deepSeq (hs.supportsHookMode "nonexistent-harness" "tool.before_execute" "block") true
      );
    in
    mkEvalCheck {
      name = "harness-specs-projections-consumed";
      cond =
        hs.hookModes == expectedHookModes
        && hs.hookModeAliases == { deny = "block"; }
        && allModeCapsPresent
        && hs.normalizeHookMode "off" == "off"
        && hs.normalizeHookMode "remind" == "remind"
        && hs.normalizeHookMode "review" == "review"
        && hs.normalizeHookMode "block" == "block"
        && hs.normalizeHookMode "deny" == "block"
        && unknownModeAttempt.success == false
        && builtins.attrNames hs.sideEffectProfiles == expectedProfiles
        && allProfilesValid
        && builtins.elem "Bash" (hs.toolsForSideEffectProfile "claude-code" "exec")
        && builtins.elem "run_command" (hs.toolsForSideEffectProfile "antigravity-cli" "exec")
        && builtins.elem "edit_file" (hs.toolsForSideEffectProfile "antigravity-cli" "workspace_mutate")
        && unknownProfileAttempt.success == false
        && builtins.attrNames hs.hookCapabilities == expectedHarnesses
        && allHookCapsCoverModes
        && hs.supportsHookMode "claude-code" "tool.before_execute" "block"
        && hs.supportsHookMode "claude-code" "tool.before_execute" "deny"
        && hs.supportsHookMode "claude-code" "tool.before_execute" "review"
        && hs.supportsHookMode "claude-code" "tool.before_execute" "off"
        && unknownHarnessAttempt.success == false;
      msg = "harness-specs-projections-consumed: lib.harnessSpecs projection check failed";
    };
}
