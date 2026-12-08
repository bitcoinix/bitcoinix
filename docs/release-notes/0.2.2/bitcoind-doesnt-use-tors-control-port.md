#### bitcoind doesn't use Tor's control port

bitcoind now always runs with `-listenonion=0`, also when `services.bitcoind.extraConfig`
sets `listenonion`. Before, a listening bitcoind kept trying to reach a Tor control port at
`127.0.0.1:9051` to create its own onion service. bitcoinix doesn't need this: it sets up
bitcoind's onion service in Tor's config (`nix-bitcoin.onionServices.bitcoind`), and the
Tor it configures has no control port. If you set up a Tor control port for bitcoind, or use
`onlynet=onion` or `privatebroadcast=1` without a proxy, see
[Upgrading to config version 0.2.2](../../upgrading/0.2.2/bitcoind-doesnt-use-tors-control-port.md).
The migration notice doesn't see a Tor daemon that NixOS doesn't manage, or settings in files
that `includeconf` loads. bitcoind logs a warning at each start while the key of the onion
service that it created is in its data dir.
