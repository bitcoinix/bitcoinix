{ pkgs ? import <nixpkgs> {} }:

let
  version = "2.0.0";
  src = pkgs.fetchgit {
    url = "https://cgit.krebsco.de/krops";
    tag = "v${version}";
    hash = "sha256-qTX/2zdP400y0zy4/QmMkM8iYTC7JmKyb6JMi9ty44c=";
  };
in {
  inherit version src;
  lib = import "${src}/lib";
  # Like upstream's `pkgs/overlay.nix`
  pkgs = rec {
    krops = let
      krops = pkgs.callPackage "${src}/pkgs/krops" { inherit populate populate-unwrapped; };
    in krops // {
      # TODO-EXTERNAL:
      # Remove when upstream's `useNixOutputMonitor` keeps the exit status of
      # nixos-rebuild.
      # By default, writeDeploy pipes nixos-rebuild through nom if nom is
      # installed on the node. The deployment then exits with nom's status,
      # which is 0 after a failed evaluation or activation.
      writeDeploy = name: args:
        krops.writeDeploy name ({ useNixOutputMonitor = false; } // args);
    };
    # populate's Nix API: a function from its arguments to a script that runs
    # `populate-unwrapped`, the program
    populate = pkgs.callPackage "${src}/pkgs/krops/populate.nix" { inherit populate-unwrapped; };
    # TODO-EXTERNAL:
    # Remove the wrapper when populate no longer passes a path below TMPDIR to
    # rsync's `-e`, and the path of its SSH control socket, which may be below
    # TMPDIR or XDG_RUNTIME_DIR, to ssh's `ControlPath`.
    # rsync splits `-e` at spaces and removes quotes, so with TMPDIR=/tmp/a\ b it
    # would run /tmp/a, which another user may have created, instead of populate's
    # ssh script. ssh's options also treat whitespace and backslashes specially.
    populate-unwrapped = let
      populate = pkgs.callPackage "${src}/pkgs/populate" {};
    in pkgs.writeShellScriptBin "populate" ''
      for dir in "''${TMPDIR:-/tmp}" "''${XDG_RUNTIME_DIR-}"; do
        case $dir in
          *[[:space:]\'\"\\]*)
            >&2 echo "error: populate can't run with whitespace, quotes or backslashes in TMPDIR or XDG_RUNTIME_DIR: $dir"
            exit 1
            ;;
        esac
      done
      exec ${populate}/bin/populate "$@"
    '';
  };
}
