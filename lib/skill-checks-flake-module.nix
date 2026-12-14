# flake-parts module: the shared skill checks, `checks.<system>.skill-layout`,
# `checks.<system>.skill-description`, and `checks.<system>.skill-lint`, run
# on the importing flake's own skills folder with the settings of its
# `skill-checks.toml` (see the README's "Skill checks" section). A flake
# without a skills folder gets none.
{ self, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      checks = ((import ./skill-checks.nix { inherit pkgs; }).forRepository self).checks;
    };
}
