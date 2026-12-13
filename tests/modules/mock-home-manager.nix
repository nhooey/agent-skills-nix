# Minimal home-manager option surface for evalModules tests. Provides just
# enough of `home.*` for the module's option declarations and
# `home.activation` writes to resolve without pulling in real home-manager.
# Pair with `mock-home-manager-lib.nix` via specialArgs to provide the
# `lib.hm.dag.entryAfter` stand-in.
{ lib, ... }:
{
  options = {
    warnings = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };
    home.homeDirectory = lib.mkOption {
      type = lib.types.str;
      default = "/home/test";
    };
    home.packages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
    };
    home.file = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.source = lib.mkOption {
            type = lib.types.unspecified;
          };
        }
      );
      default = { };
    };
    xdg.dataFile = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.source = lib.mkOption {
            type = lib.types.unspecified;
          };
        }
      );
      default = { };
    };
    programs.direnv.stdlib = lib.mkOption {
      type = lib.types.lines;
      default = "";
    };
    lib = lib.mkOption {
      type = lib.types.attrsOf lib.types.unspecified;
      default = { };
    };
    home.activation = lib.mkOption {
      # `data` is what `lib.hm.dag.entryAfter` puts the script text into;
      # tests assert on it directly.
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.data = lib.mkOption { type = lib.types.str; };
          options.after = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
          options.before = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
        }
      );
      default = { };
    };
  };

  config = {
    lib.file.mkOutOfStoreSymlink = path: {
      __outOfStoreSymlink = true;
      target = toString path;
    };
  };
}
