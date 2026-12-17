{ pkgs ? import <nixpkgs> {} }:

let
  version = "1.31.1";
  src = pkgs.fetchgit {
    url = "https://cgit.krebsco.de/krops";
    tag = "v${version}";
    hash = "sha256-qYCxvdJ9RHz+Sh2HLv6zVU10J3UT85FgpEQJEjJFXbU=";
  };

  # TODO-EXTERNAL:
  # Remove when upstream keeps the ssh control socket path within the
  # 104-108 bytes of a Unix socket path.
  # populate creates its control socket at
  # `$TMPDIR/populate.XXXXXXXX/ssh-%r@%h:%p.sock`, which is too long with the
  # default TMPDIR on macOS, within nix-shell on CI, or for an onion host, and
  # ssh then fails. The patch moves only the socket to a private /tmp
  # directory and names it by the hashed `%C`. Sources keep using TMPDIR,
  # where `pass` and `passage` decrypt secrets.
  patchedSrc = pkgs.applyPatches {
    name = "krops-${version}-patched";
    inherit src;
    patches = [
      ./populate-control-socket.patch
      # TODO-EXTERNAL:
      # Remove when upstream lets a file source keep the target's modes.
      # populate then reads `perms` from a file source. Only populateSecrets
      # below sets it, because krops' source types don't declare it.
      ./populate-secrets-perms.patch
    ];
  };
in {
  inherit version src;
  lib = import "${src}/lib";
  pkgs = rec {
    krops = let
      krops = pkgs.callPackage "${src}/pkgs/krops" { populate = populateSecrets; };
      # The krops module uses the source `secrets` as the node's secretsDir.
      # With `rsync -p`, the secrets dir and the secrets got their local modes,
      # so services couldn't read their secrets until setup-secrets ran at the
      # end of the activation, or at all after a failed build. So the sync
      # keeps their modes on the node. It compares checksums, so that a secret
      # with the same content but a new mtime keeps its owner too.
      populateSecrets = args: populate (
        if args.source.secrets.type or null == "file"
          then pkgs.lib.recursiveUpdate args {
            source.secrets.file = { perms = false; useChecksum = true; };
          }
          else args
      );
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
    populate = pkgs.callPackage "${patchedSrc}/pkgs/populate" {};
  };
}
