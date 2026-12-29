# The secure-node preset plus all shipped services, Core Lightning plugins and
# backups. This combines optional features to scan their packages, it isn't a
# recommended config. Hardware wallets are host tooling, not node services.
#
# CVE-scan target (test/ci/cve.py): vulnix scans this system's RUNTIME
# closure, the software a user actually runs (bitcoind, clightning, lnd,
# electrs, fulcrum, btcpayserver, nbxplorer, mempool, rtl, kernel, systemd,
# openssl, ...), NOT build-time dependencies like compilers, which are what a
# test-derivation closure drags in and are irrelevant to a deployed node.
#
# Built with:  nix build --impure -f test/ci/scan-node.nix
let
  f = builtins.getFlake (builtins.toString ./../..);
  lib = f.inputs.nixpkgs.lib;
in
(lib.nixosSystem {
  system = "x86_64-linux";
  modules = [
    f.nixosModules.default
    # The recommended deployment, not the bare service set: secure-node pulls
    # in tor (client + onion services, the largest continuously exposed parsing
    # surface on a real node), the operator/doas setup, nodeinfo and the preset
    # infrastructure; backups adds duplicity. Without these the scan would skip
    # exactly the components a deployed node exposes.
    "${f.outPath}/modules/presets/secure-node.nix"
    # The WireGuard preset adds wireguard-tools and qrencode to the closure of
    # nodes that use it, and lndconnect with `services.lnd.lndconnect.enable`.
    "${f.outPath}/modules/presets/wireguard.nix"
    {
      nix-bitcoin.generateSecrets = true;
      nix-bitcoin.nodeinfo.enable = true;
      services.backups.enable = true;
      services.bitcoind.enable = true;
      # Adds i2pd
      services.bitcoind.i2p = true;

      services.clightning.enable = true;
      services.clightning.plugins = {
        clboss.enable = true;
        clnrest.enable = true;
        currencyrate.enable = true;
        feeadjuster.enable = true;
        monitor.enable = true;
        rebalance.enable = true;
        trustedcoin.enable = true;
        zmq.enable = true;
      };
      # Encrypted replication to a remote target pulls in gocryptfs and sshfs
      services.clightning.replication = {
        enable = true;
        encrypt = true;
        sshfs.destination = "user@backup.example.com:";
      };
      services.lnd.enable = true;
      # clightning and lnd both default to 9735 (asserted in modules/lnd.nix)
      services.lnd.port = 9736;
      # Keeps lndconnect in the scan. The WireGuard preset no longer needs it.
      services.lnd.lndconnect.enable = true;
      services.charge-lnd.enable = true;
      services.cdk-mintd.enable = true;
      # Include the BIP39 mnemonic generator used for the optional BDK wallet.
      services.cdk-mintd.onchain.enable = true;
      services.orchard.enable = true;
      services.unbeholden-lnurl.enable = true;
      services.unbeholden-lnurl.settings.addresses.scan = {
        description = "CVE scan";
        min_sendable = 1000;
        max_sendable = 1000000;
      };
      # Uses the default signet servers. The network doesn't change the package.
      services.barkd.enable = true;

      # bitcoind uses 8333 for P2P and 28332/28333 for LND's ZMQ feeds.
      services.rbitcoin.enable = true;
      services.rbitcoin.port = 28334;

      services.electrs.enable = true;
      services.fulcrum.enable = true;
      # electrs and fulcrum both default to 50001 (asserted in modules/fulcrum.nix)
      services.fulcrum.port = 50002;

      services.btcpayserver.enable = true;
      services.btcpayserver.lightningBackend = "lnd";
      services.mempool.enable = true;
      services.unbeholden-wallet.enable = true;
      services.rtl.enable = true;
      # RTL asserts that at least one node interface is enabled
      services.rtl.nodes.clightning.enable = true;
      services.rtl.nodes.lnd.enable = true;

      # Minimal boot/fs so the system evaluates and builds a toplevel.
      boot.loader.grub.enable = false;
      fileSystems."/" = { device = "/dev/disk/by-label/nixos"; fsType = "ext4"; };
      system.stateVersion = "26.05";
    }
  ];
}).config.system.build.toplevel
