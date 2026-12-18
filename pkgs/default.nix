let
  nixpkgsPinned = import ./nixpkgs-pinned.nix;
in
# Set default values for use without flakes
{ pkgs ? import nixpkgsPinned.nixpkgs { config = {}; overlays = []; }
}:
let self = {
  clightning-plugins = pkgs.lib.recurseIntoAttrs (
    (import ./clightning-plugins/python.nix pkgs self.nbPython3Packages) // {
      inherit (pkgs.callPackage ./clightning-plugins/rust.nix { inherit (self.pinned) clightning; })
        clnrest currencyrate;
    }
  );
  inherit (pkgs.callPackage ./mempool { inherit (self) fetchNodeModules; })
    mempool-backend
    mempool-frontend
    mempool-rust-gbt
    mempool-nginx-conf;
  rbitcoin-space = pkgs.callPackage ./rbitcoin-space { };
  unbeholden-wallet = pkgs.callPackage ./unbeholden-wallet {};
  unbeholden-lnurl = pkgs.callPackage ./unbeholden-lnurl { };
  cashu-orchard = pkgs.callPackage ./cashu-orchard { };

  inherit (self.pyPkgs.nbPython3PackagesWithUnlockedEcdsa) hwi;

  pyPkgs = import ./python-packages pkgs pkgs.python3;
  inherit (self.pyPkgs)
    nbPython3Packages;

  fetchNodeModules = pkgs.callPackage ./build-support/fetch-node-modules.nix { };

  # Internal pkgs
  krops = import ./krops { inherit pkgs; };

  pinned = {
    inherit (pkgs)
      bark-wallet
      bitcoind
      cashu-cdk
      charge-lnd
      clightning
      electrs
      extra-container
      fulcrum
      lnd
      lndconnect
      lndinit
      nbxplorer
      rbitcoin
      rtl;

    inherit pkgs;

    # A connection on a unix socket has no client address. See modules/btcpayserver.nix.
    btcpayserver = pkgs.btcpayserver.overrideAttrs (old: {
      patches = (old.patches or []) ++ [ ./btcpayserver/client-address.patch ];
    });

    clboss = pkgs.clboss.overrideAttrs (old: {
      patches = (old.patches or []) ++ [
        # Read stdin in a thread of its own. Otherwise, blocking connects
        # (e.g. while Tor is unreachable) delay clboss's `rpc_command` hook
        # replies, and lightningd holds every RPC command for minutes.
        # The code change of https://github.com/ksedgwic/clboss/pull/410 on v0.17.3,
        # without its CHANGELOG entry.
        # TODO-EXTERNAL: Remove the patch and this override once the clboss of
        # nixpkgs includes the fix.
        ./clboss/stdin-thread.patch
      ];
    });

    trustedcoin = pkgs.trustedcoin.overrideAttrs (old: {
      patches = (old.patches or []) ++ [
        # Redact the bitcoind RPC password in the startup log.
        # https://github.com/nbd-wtf/trustedcoin/pull/43
        (pkgs.fetchpatch {
          url = "https://github.com/nbd-wtf/trustedcoin/commit/e0b3c10f031b6a9b5267dee92c473e75ef9d9a42.patch";
          hash = "sha256-GlEe4jD6oViqB9C2rl45kBiYStvP8dWpMAq+uVDWh/M=";
        })

        # Fix getchaininfo initialization races and reporting height 0 without a source.
        # https://github.com/nbd-wtf/trustedcoin/pull/44
        (pkgs.fetchpatch {
          url = "https://github.com/nbd-wtf/trustedcoin/commit/3210fc9a5893cde597905dd3e6577d9791ae690d.patch";
          hash = "sha256-OPkZOf3t13Ti//WWfHII+KXSreXYYj2ogmRL0KZ5nvY=";
        })
        (pkgs.fetchpatch {
          url = "https://github.com/nbd-wtf/trustedcoin/commit/21a1f43ffd558f79e145ae70f26f682eef19c1fe.patch";
          hash = "sha256-1Sr1WQYmCEmJpTq/YMxWx3EtE8xP+4fZKwgQUksc6CU=";
        })
      ];
    });

    # Adopt the SAM sockets that systemd holds (modules/i2pd-sam-socket.nix)
    i2pd = pkgs.i2pd.overrideAttrs (old: {
      patches = (old.patches or []) ++ [ ./i2pd/sam-socket-activation.patch ];
    });
  };

  modulesPkgs = self // self.pinned;
}; in self
