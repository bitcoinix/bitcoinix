{ pkgs ? import <nixpkgs> {} }:

let
  # update.sh updates `version` and `srcHash`, and no other hash
  version = "2.0.0";
  srcHash = "sha256-qTX/2zdP400y0zy4/QmMkM8iYTC7JmKyb6JMi9ty44c=";
  src = pkgs.fetchgit {
    url = "https://cgit.krebsco.de/krops";
    tag = "v${version}";
    hash = srcHash;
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
      # Remove when a krops release keeps the exit status of nixos-rebuild with
      # `useNixOutputMonitor` (https://github.com/krebs/krops/pull/44).
      # By default, writeDeploy pipes nixos-rebuild through nom if nom is
      # installed on the node. The deployment then exits with nom's status,
      # which is 0 after a failed evaluation or activation.
      writeDeploy = name: args:
        krops.writeDeploy name ({ useNixOutputMonitor = false; } // args);
    };
    # populate's Nix API: a function from its arguments to a script that runs
    # `populate-unwrapped`, the program
    populate = pkgs.callPackage "${src}/pkgs/krops/populate.nix" { inherit populate-unwrapped; };
    # populate, the program, with fixes that upstream hasn't released yet.
    # TODO-EXTERNAL:
    # Remove each patch when a krops release includes it. The patches only
    # touch `src/` of populate's source, the directory `pkgs/populate`.
    populate-unwrapped = (pkgs.callPackage "${src}/pkgs/populate" {}).overrideAttrs (old: {
      patches = old.patches or [] ++ [
        # Keep the sentinel, /var/src/.populate, private to its owner.
        # populate creates it, and its lock, with the umask of the SSH session,
        # so any user on the node could read the run records, and hold a shared
        # lock, which makes every deployment wait until they release it. With
        # the patch, populate also restricts an existing sentinel, and replaces
        # a lock that isn't private once it holds it.
        # https://github.com/krebs/krops/pull/42
        (pkgs.fetchpatch {
          url = "https://github.com/krebs/krops/commit/f1bc5b4bbab6c328b91a6599157db1fdd2d7ab58.patch";
          relative = "pkgs/populate";
          includes = [ "src/*" ];
          hash = "sha256-JjeDQa80fnTgZL/HmWggNNMvIEbrch86OhOSPQcUnvg=";
        })
        # Keep the ssh scripts and the SSH control socket in directories whose
        # paths rsync's `-e` and ssh's `ControlPath` take as they are. With a
        # TMPDIR like "/tmp/a b" that is too long for the socket, rsync would
        # run /tmp/a, which another user may have created, instead of
        # populate's ssh script.
        # https://github.com/krebs/krops/pull/43
        (pkgs.fetchpatch {
          url = "https://github.com/krebs/krops/commit/718e1b3363d7a9dbc3655bcae363bd6e1d9c39f9.patch";
          relative = "pkgs/populate";
          includes = [ "src/*" ];
          hash = "sha256-n6L5QnkSY7fNi1L1BPF77/F4wCacjiHbYFfEfvOpcyo=";
        })
        # Run the ssh scripts with sh, so a TMPDIR on a file system mounted
        # noexec works. Unpatched, populate can't run them there, and fails
        # before it reaches the node.
        # https://github.com/krebs/krops/pull/45
        (pkgs.fetchpatch {
          url = "https://github.com/krebs/krops/commit/53e6bf3a26b10a5c1d9c5987b122e382dd5e0920.patch";
          relative = "pkgs/populate";
          includes = [ "src/*" ];
          hash = "sha256-dOV8YLQvOq5/uH75DXFbCSghLPXlPuoXJib8hTVkoWw=";
        })
      ];
    });
  };
}
