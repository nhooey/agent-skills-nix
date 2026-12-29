# The shared skill checks, `skill-layout`, `skill-description`, and
# `skill-lint`, which lib/skill-checks-flake-module.nix hands every flake
# that imports `flakeModules.skillChecks`. Each runs a script on the
# repository's skills folder, with the settings of lib/config/skill-checks.toml
# under the repository's own `skill-checks.toml`.
{ pkgs }:
let
  inherit (pkgs) lib;
  constants = import ./constants.nix;

  defaults = builtins.fromTOML (builtins.readFile ./config/skill-checks.toml);

  # `over` merged onto `base` key by key: tables merge, and any other value
  # replaces the default whole. A key `base` lacks, or a value of another
  # type than the default's, is an error naming the key.
  merge =
    where: base: over:
    base
    // lib.mapAttrs (
      key: value:
      let
        at = "${where}${key}";
        expected = builtins.typeOf base.${key};
      in
      if !(base ? ${key}) then
        throw "skill-checks.toml: `${at}` is no setting of the skill checks"
      else if builtins.typeOf value != expected then
        throw "skill-checks.toml: `${at}` is a ${builtins.typeOf value}, not a ${expected}"
      else if builtins.isAttrs value then
        merge "${at}." base.${key} value
      else
        value
    ) over;

  # The folders directly in `path`, leaving out hidden ones and Python's
  # caches; none when `path` doesn't exist.
  foldersIn =
    path:
    lib.optionals (builtins.pathExists path) (
      lib.attrNames (
        lib.filterAttrs (
          name: type: type == "directory" && !(lib.hasPrefix "." name) && name != "__pycache__"
        ) (builtins.readDir path)
      )
    );

  # The `skillName` a skill's own flake.nix hands `mkSkillFlake`, read by
  # calling its `outputs` with a `mkSkillFlake` that returns its arguments
  # as they are; null when that yields no string. Its other inputs are
  # empty sets, so an `outputs` that reads anything from them, or names
  # agent-skills-nix's input otherwise, stops the whole evaluation:
  # `tryEval` catches only `throw` and `assert`. The README states the form
  # the `skill-flake` rule reads.
  skillNameInFlake =
    file:
    let
      outputs = (import file).outputs or null;
      mkSkillFlakeStub.lib.mkSkillFlake = args: args;
      stubs = {
        self = { };
        nixpkgs = { };
        ${constants.name} = mkSkillFlakeStub;
        # Legacy flake input name read for skill flakes that still name the input agent-skill-flake.
        ${constants.legacyName} = mkSkillFlakeStub;
      };
      wanted = builtins.functionArgs outputs;
      inputs = if wanted == { } then stubs else lib.mapAttrs (name: _: stubs.${name} or { }) wanted;
      read = builtins.tryEval (
        let
          name = (outputs inputs).skillName or null;
        in
        if builtins.isString name then name else null
      );
    in
    if builtins.isFunction outputs && read.success then read.value else null;

  programs = {
    skill-layout = pkgs.writeShellApplication {
      name = "skill-layout-check";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.findutils
        pkgs.jq
        # The Python pylint runs on, for its tokenize.
        pkgs.python3
        pkgs.fawltydeps
        pkgs.pylint
        pkgs.ruff
      ];
      # Interpolated, so each file is copied to the store and the program
      # depends on it.
      runtimeEnv = {
        SKILL_CHECKS_PYLINTRC = "${./config/skill-checks-pylintrc}";
        SKILL_CHECKS_RUFF = "${./config/skill-checks-ruff.toml}";
        TOOL_NAME = constants.name;
      };
      text = builtins.readFile ./bash/skill-layout-check.sh;
    };
    skill-description = pkgs.writeShellApplication {
      name = "skill-description-check";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.findutils
        pkgs.gnugrep
        pkgs.jq
        pkgs.yq-go
        pkgs.lychee
      ];
      # lychee builds a reqwest TLS client even with --offline; in a Linux Nix
      # build sandbox SSL_CERT_FILE is /no-cert-file.crt, which makes lychee
      # abort before checking local files.
      runtimeEnv = {
        SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      };
      text = builtins.readFile ./bash/skill-description-check.sh;
    };
    skill-lint = pkgs.stdenvNoCC.mkDerivation {
      pname = "skill-lint";
      version = "0.1.0";
      src = ./python;
      nativeBuildInputs = [ pkgs.makeWrapper ];
      dontBuild = true;
      installPhase = ''
        install -Dm644 skill_lint.py "$out/lib/python/skill_lint.py"
        install -Dm644 skill_preferences.py "$out/lib/python/skill_preferences.py"
        makeWrapper ${pkgs.python3}/bin/python3 "$out/bin/skill-lint" \
          --add-flags "-I" \
          --add-flags "$out/lib/python/skill_lint.py"
      '';
      meta = {
        description = "Lint skill Related skills completeness, preference schemas, router core invariants, cross-layer duplication, and harness specificity.";
        mainProgram = "skill-lint";
      };
    };
    skill-shipped-links = pkgs.writeShellApplication {
      name = "skill-shipped-links-check";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.findutils
        pkgs.jq
        pkgs.lychee
      ];
      # lychee builds a reqwest TLS client even with --offline; in a Linux Nix
      # build sandbox SSL_CERT_FILE is /no-cert-file.crt, which makes lychee
      # abort before checking local files.
      runtimeEnv = {
        SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      };
      meta = {
        description = "Verify every local Markdown link in shipped skill files resolves inside the packaged skill.";
        mainProgram = "skill-shipped-links-check";
      };
      text = builtins.readFile ./bash/skill-shipped-links-check.sh;
    };
    skill-scripts = pkgs.writeShellApplication {
      name = "skill-scripts-check";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.findutils
        pkgs.gnugrep
        pkgs.python3
        pkgs.ruff
        pkgs.shellcheck
        pkgs.shfmt
      ];
      runtimeEnv = {
        SKILL_SCRIPTS_RUFF_CONFIG = "${./config/skill-scripts-ruff.toml}";
      };
      meta = {
        description = "Lint shipped shell and Python scripts under skills/*/scripts/ using pure nixpkgs tools.";
        mainProgram = "skill-scripts-check";
      };
      text = builtins.readFile ./bash/skill-scripts-check.sh;
    };
    skill-public-leak = pkgs.stdenvNoCC.mkDerivation {
      pname = "skill-public-leak-check";
      version = "0.1.0";
      src = ./python;
      nativeBuildInputs = [ pkgs.makeWrapper ];
      dontBuild = true;
      installPhase = ''
        install -Dm644 skill_public_leak.py "$out/lib/python/skill_public_leak.py"
        makeWrapper ${pkgs.python3}/bin/python3 "$out/bin/skill-public-leak-check" \
          --add-flags "-I" \
          --add-flags "$out/lib/python/skill_public_leak.py"
      '';
      meta = {
        description = "Fail when public skill files contain host-specific home paths or configured private identifiers.";
        mainProgram = "skill-public-leak-check";
      };
    };
  };

  # Pure-nixpkgs mechanical check builders over packaged or source skill paths.
  mkShippedLinksCheck =
    {
      skills,
      name ? "skill-shipped-links",
      ignorePatterns ? [ ],
    }:
    let
      skillsList = if builtins.isList skills then skills else [ skills ];
      ignoreArgs = lib.concatMap (p: [
        "--ignore-pattern"
        p
      ]) ignorePatterns;
      cmdArgs = lib.escapeShellArgs (
        [ (lib.getExe programs.skill-shipped-links) ] ++ ignoreArgs ++ map (s: "${s}") skillsList
      );
    in
    pkgs.runCommand "${name}-check" { } ''
      ${cmdArgs} >"$out"
    '';

  mkShippedScriptsCheck =
    {
      skills,
      name ? "skill-scripts",
      shellcheckSeverity ? "style",
      checkShfmt ? false,
      ruffConfig ? null,
    }:
    let
      skillsList = if builtins.isList skills then skills else [ skills ];
      cmdArgs = lib.escapeShellArgs (
        [
          (lib.getExe programs.skill-scripts)
          "--shellcheck-severity"
          shellcheckSeverity
        ]
        ++ lib.optional checkShfmt "--check-shfmt"
        ++ lib.optionals (ruffConfig != null) [
          "--ruff-config"
          "${ruffConfig}"
        ]
        ++ map (s: "${s}") skillsList
      );
    in
    pkgs.runCommand "${name}-check" { } ''
      ${cmdArgs} >"$out"
    '';

  mkPublicLeakCheck =
    {
      paths,
      name ? "skill-public-leak",
      checkHomePaths ? true,
      forbiddenTerms ? [ ],
      allowedHomeNames ? [ "Shared" ],
      allowPatterns ? [ ],
    }:
    let
      pathsList = if builtins.isList paths then paths else [ paths ];
      cmdArgs = lib.escapeShellArgs (
        [
          (lib.getExe programs.skill-public-leak)
          "--strict-home-names"
        ]
        ++ lib.optional (!checkHomePaths) "--no-home-paths"
        ++ lib.concatMap (n: [
          "--allow-home-name"
          n
        ]) allowedHomeNames
        ++ lib.concatMap (t: [
          "--forbid"
          t
        ]) forbiddenTerms
        ++ lib.concatMap (p: [
          "--allow-pattern"
          p
        ]) allowPatterns
        ++ map (p: "${p}") pathsList
      );
    in
    pkgs.runCommand "${name}-check" { } ''
      ${cmdArgs} >"$out"
    '';

  # The section of skill-checks.toml each check takes its settings from.
  sections = {
    skill-layout = "layout";
    skill-description = "description";
    skill-lint = "lint";
  };

  # Everything the checks need from the repository whose root is `root`: a
  # path, or a flake's `self`.
  forRepository =
    root:
    let
      rootPath = if builtins.isAttrs root then root.outPath else root;
      at = sub: rootPath + "/${sub}";

      settingsFile = at "skill-checks.toml";
      settings = merge "" defaults (
        lib.optionalAttrs (builtins.pathExists settingsFile) (
          builtins.fromTOML (builtins.readFile settingsFile)
        )
      );

      # A repository without a skills folder gets no check. One whose skills
      # folder holds no skill, such as one kept with only a .gitkeep, gets
      # both, and each fails on the `skills-exist` rule.
      skillsPath = at settings.skills-dir;
      hasSkillsFolder = builtins.pathExists skillsPath;

      # The skills folder alone in the store, so a check reruns only when a
      # skill changes.
      skills = builtins.path {
        path = skillsPath;
        name = "skills";
      };

      # What the scripts can't see in the skills folder: the folders in the
      # repository's tests/, and the `skillName` of each skill's own
      # flake.nix, read only when the `skill-flake` rule is on.
      repository = {
        tests = foldersIn (at "tests");
        skill-flakes = lib.optionalAttrs settings.description.skill-flake (
          lib.genAttrs (lib.filter (name: builtins.pathExists (skillsPath + "/${name}/flake.nix")) (
            foldersIn skillsPath
          )) (name: skillNameInFlake (skillsPath + "/${name}/flake.nix"))
        );
      };

      input = pkgs.writeText "skill-checks.json" (builtins.toJSON (settings // { inherit repository; }));

      check =
        name:
        pkgs.runCommand "${name}-check" { } ''
          ${lib.getExe programs.${name}} --settings ${input} ${skills}
          touch "$out"
        '';
    in
    {
      inherit settings input skills;
      checks = lib.genAttrs (lib.filter (name: hasSkillsFolder && settings.${sections.${name}}.enable) (
        lib.attrNames sections
      )) check;
    };
in
{
  inherit
    defaults
    programs
    forRepository
    mkShippedLinksCheck
    mkShippedScriptsCheck
    mkPublicLeakCheck
    ;
}
