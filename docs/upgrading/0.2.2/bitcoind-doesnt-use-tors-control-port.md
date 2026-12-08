#### bitcoind doesn't use Tor's control port

bitcoind now always runs with `-listenonion=0`. Setting `listenonion` in
`services.bitcoind.extraConfig` has no effect, also in a network section like `[main]`,
because the command line takes precedence over `bitcoin.conf`. bitcoind no longer
connects to a Tor control port (`127.0.0.1:9051` or `torcontrol`). Before, a bitcoind
that listened for peers created and announced its own onion service through a Tor control
port that you set up, for example with `services.tor.settings.ControlPort`, and used Tor's
SOCKS port from there for connections to onion peers. Without a proxy for onion peers,
bitcoind now doesn't start with `onlynet=onion` in `extraConfig`, or with
`privatebroadcast=1` and without I2P.

The migration notice for this change sees only Tor's NixOS config (`services.tor`) and
`services.bitcoind.extraConfig`. It doesn't see a Tor daemon that NixOS doesn't manage, or
the settings in files that `includeconf` loads. It appears whenever bitcoind loads files
with `includeconf` in `extraConfig`, so check these files for `listen` and the settings
above. It doesn't appear with the `bitcoind-remote.nix` preset, which runs no local bitcoind.
If bitcoind created its own onion service, it stored its key in `onion_v3_private_key` in
`services.bitcoind.networkDir` (`/var/lib/bitcoind` on mainnet by default). While this
file exists, bitcoind logs a warning at each start. After migrating, rename it in the same
dir, for example to `onion_v3_private_key.old`. It keeps its permissions and stays in
backups of the data dir. Before you roll back to an older bitcoinix release, rename it back,
so that bitcoind announces its old onion address again. Without the key, it creates a new
one. Delete the key when you no longer need the old address.

To keep an onion service that bitcoind announces to peers, use the one that Tor creates
from its config:
```nix
nix-bitcoin.onionServices.bitcoind.public = true;
```
Its onion address differs from the one bitcoind created. It's in
`/var/lib/onion-addresses/services/bitcoind`.

To keep connecting to onion peers, give bitcoind a proxy. To route bitcoind's outgoing
connections through Tor, as the `enable-tor.nix` preset does:
```nix
services.tor = {
  enable = true;
  client.enable = true;
};
services.bitcoind.tor.proxy = true;
```
To use Tor only for onion peers and keep connecting to other peers directly, as before:
```nix
services.tor = {
  enable = true;
  client.enable = true;
};
services.bitcoind.extraConfig = ''
  onion=${config.nix-bitcoin.torClientAddressWithPort}
'';
```
`config.nix-bitcoin.torClientAddressWithPort` is Tor's SOCKS address, which is on the
bridge with netns-isolation. Both proxies also let `privatebroadcast` send transactions
through Tor. To send them through I2P instead, set `services.bitcoind.i2p = true;`, or
`"only-outgoing"` without incoming I2P connections.

You can remove the Tor control port and `torcontrol`, `torpassword` and `listenonion`
from `extraConfig` if nothing else uses them.
