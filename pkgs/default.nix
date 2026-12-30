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
  unbeholden-wallet = pkgs.callPackage ./unbeholden-wallet {};
  unbeholden-lnurl = pkgs.callPackage ./unbeholden-lnurl { };
  cashu-orchard = pkgs.callPackage ./cashu-orchard { };

  inherit (self.pyPkgs.nbPython3PackagesWithUnlockedEcdsa) hwi;

  pyPkgs = import ./python-packages pkgs.python3;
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
      clboss
      clightning
      electrs
      extra-container
      fulcrum
      lnd
      lndconnect
      lndinit
      nbxplorer;

    inherit pkgs;

    btcpayserver = pkgs.btcpayserver.overrideAttrs (old: {
      patches = (old.patches or []) ++ [
        # A connection on a unix socket has no client address. See modules/btcpayserver.nix.
        ./btcpayserver/client-address.patch
        # BTCPay 2.5.0 ignores `certfilepath` and `certthumbprint` and can't connect
        # to lnd's self-signed cert. This brings back `certthumbprint`, which
        # modules/btcpayserver.nix uses. Backport of commit 5eade32f without its test
        # and UI text changes; the `IsSafeLightningConnectionString` hunk is adapted
        # to 2.5.0, which still has the `allowinsecure` check.
        # https://github.com/btcpayserver/btcpayserver/pull/7939
        # TODO-EXTERNAL: drop with the BTCPay release that includes it
        ./btcpayserver/lnd-certthumbprint.patch
      ];
    });

    # With the scoped `overrides` that RTL 0.15.19 added to its package.json, npm also
    # reads registry metadata during the offline install, which only version 2 of the
    # npm deps contains. Only replace the npm deps that lack it, so that other RTL
    # versions and a fixed nixpkgs keep theirs (`useVersionLockedPkgs = false` allows
    # any revision).
    # TODO-EXTERNAL: Remove this override once nixos-unstable has
    # https://github.com/NixOS/nixpkgs/pull/608069
    rtl =
      if (pkgs.rtl.npmDeps.outputHash or null) == "sha256-r/EvaYf5mWMTJ5/MEBX2FmaNlt2pYLHyXPO1df0P2YE="
      then pkgs.rtl.overrideAttrs (final: old: {
        npmDeps = pkgs.fetchNpmDeps {
          inherit (final) src;
          name = "${final.pname}-${final.version}-npm-deps";
          fetcherVersion = 2;
          hash = "sha256-rcjF/Ch99YVR+sKGeqx/QCCV+uqgKKORxzAWkdqjB6Y=";
        };
        env = old.env // { NIX_NPM_FETCHER_VERSION = "2"; };
        # These tests expect the channel backups to be written within 1 s or 100 ms,
        # which is too short for slow or busy builders.
        postPatch = old.postPatch + ''
          substituteInPlace test/backend/lnd-getinfo-backup.test.mjs \
            --replace-fail "setTimeout(resolve, 1000)" "setTimeout(resolve, 10000)" \
            --replace-fail "setTimeout(resolve, 100))" "setTimeout(resolve, 10000))"
        '';
      })
      else pkgs.rtl;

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
