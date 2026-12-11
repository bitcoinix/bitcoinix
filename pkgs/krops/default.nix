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
    populate-unwrapped = pkgs.callPackage "${src}/pkgs/populate" {};
  };
}
