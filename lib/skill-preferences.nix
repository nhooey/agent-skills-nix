# Skill preferences resolver & schema validator (`skill-preferences-check`)
# and its Nix check builder (`mkPreferencesCheck`). Validates user and project
# `.agents/skills/<skill>.preferences.md` files against active reconciled
# skills' `preferences.defaults.md` schemas.
let
  mkProgram =
    { pkgs }:
    pkgs.stdenvNoCC.mkDerivation {
      pname = "skill-preferences-check";
      version = "0.1.0";
      src = ./python;
      nativeBuildInputs = [ pkgs.makeWrapper ];
      dontBuild = true;
      installPhase = ''
        install -Dm644 skill_preferences.py "$out/lib/python/skill_preferences.py"
        makeWrapper ${pkgs.python3}/bin/python3 "$out/bin/skill-preferences-check" \
          --add-flags "-I" \
          --add-flags "$out/lib/python/skill_preferences.py"
      '';
      meta = {
        description = "Resolve and validate skill preferences against active reconciled skill schemas.";
        mainProgram = "skill-preferences-check";
      };
    };

  # Pure Nix check builder over an active skills directory (or skill env drv)
  # plus optional project/user preferences directories and baseline JSON.
  mkPreferencesCheck =
    {
      pkgs,
      name ? "skill-preferences",
      skillsDir,
      projectDir ? null,
      projectSkillsDir ? null,
      userSkillsDir ? null,
      baseline ? null,
    }:
    let
      inherit (pkgs) lib;
      program = mkProgram { inherit pkgs; };
      projectArg = lib.optionalString (
        projectDir != null
      ) "--project-dir ${lib.escapeShellArg "${projectDir}"}";
      projectSkillsArg = lib.optionalString (
        projectSkillsDir != null
      ) "--project-skills-dir ${lib.escapeShellArg "${projectSkillsDir}"}";
      userSkillsArg = lib.optionalString (
        userSkillsDir != null
      ) "--user-skills-dir ${lib.escapeShellArg "${userSkillsDir}"}";
      baselineArg = lib.optionalString (
        baseline != null
      ) "--baseline ${lib.escapeShellArg "${baseline}"}";
    in
    pkgs.runCommand "${name}-check" { } ''
      ${lib.getExe program} validate \
        --skills-dir ${lib.escapeShellArg "${skillsDir}"} \
        ${projectArg} \
        ${projectSkillsArg} \
        ${userSkillsArg} \
        ${baselineArg} \
        >"$out"
    '';
in
{
  inherit mkProgram mkPreferencesCheck;
}
