#### Bark wallet daemon

Add the `services.barkd` service, which runs `barkd`, the REST daemon of
[Bark](https://gitlab.com/ark-bitcoin/bark), with the `bark-wallet` 0.9.0 package.
Bark is a wallet for the Ark protocol: it holds and sends bitcoin off-chain with
an Ark server and can always exit on-chain on its own. The wallet uses signet by
default and can use the local bitcoind as its chain source, through a dedicated RPC
user that may also call `submitpackage`. With the `secure-node.nix` preset, it
reaches the Ark server and Esplora through Tor. The operator calls the API with
`barkd-cli`. Backups include a consistent copy of the wallet's mnemonic and
database. barkd can also serve Nostr Wallet Connect, whose relay connections don't
use Tor. See the
[Bark guide](../../service/barkd.md).
