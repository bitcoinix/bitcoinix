# Bark

> The examples assume the `secure-node.nix` preset; see [Using services](../services.md).

[Bark](https://gitlab.com/ark-bitcoin/bark) is a wallet for the
[Ark protocol](https://docs.second.tech), built by Second. Ark lets you hold and
send bitcoin off-chain together with an Ark server, while you can always exit
on-chain on your own. bitcoinix runs `barkd`, Bark's REST daemon, via the
`services.barkd` options and the `barkd` systemd service.

```nix
services.barkd.enable = true;
```

By default, the wallet uses signet, Second's public signet Ark server
(`https://ark.signet.2nd.dev`) and Second's signet Esplora server.

## Chain source

With the default `chainSource = "esplora"`, the wallet asks the Esplora server about
each of its addresses, so the server can link them to each other. On mainnet, the
default Esplora server is Second's, which also runs the Ark server. Use your local
bitcoind instead (mainnet or regtest only):

```nix
services.barkd = {
  enable = true;
  network = "mainnet";
  arkServer = "https://...";
  chainSource = "bitcoind"; # Also enables bitcoind `txindex`
};
```

barkd then connects to bitcoind with its own RPC user, which may also call
`submitpackage` to broadcast exit transactions.

## Tor

The `secure-node.nix` preset enables `services.barkd.tor.proxy` and
`services.barkd.tor.enforce`. Connections to the Ark server and to Esplora then go
through Tor, including the ones made during wallet creation. The connection to the
local bitcoind never uses Tor, so `chainSource = "bitcoind"` also works with
[network namespace isolation](../configuration.md#network-namespace-isolation).

## Wallet and backups

On first start, barkd creates a wallet with a fresh mnemonic, stored in
`/var/lib/barkd/mnemonic`. This needs the Ark server and the chain source to be
reachable. Keep a copy of the mnemonic off the node.

[Backups](backups.md) include `/var/lib/barkd` with the mnemonic. barkd writes its
wallet database `db.sqlite` while the backup runs, so the backup leaves it out. Before
each backup, the `barkd-backup` unit writes a consistent copy of it to
`/var/lib/barkd-backup/db.sqlite`, which the backup includes.

Restore the wallet from the database copy where you can. Restoring only the mnemonic
(see below) recovers the wallet's VTXOs from the Ark server, which has to be trusted to
report them completely. To restore the copy, deploy with `services.barkd.createWallet = false;`,
then, as root:

```shell
systemctl stop barkd
install -o barkd -g barkd -m 600 <mnemonic from the backup> /var/lib/barkd/mnemonic
install -o barkd -g barkd -m 600 <db.sqlite from the backup> /var/lib/barkd/db.sqlite
systemctl start barkd
```

The copy is from the last backup: it lacks VTXOs the wallet received after that.

## Using the REST API

barkd listens on `127.0.0.1:3030`. All endpoints except `/ping` require the
bearer token in `/var/lib/barkd/auth_token`.
The operator user can call the API with `barkd-cli`, which adds the token:

```shell
barkd-cli wallet/balance
barkd-cli wallet/addresses/next -X POST
barkd-cli wallet/send -X POST --json '{"destination": "...", "amount_sat": 1000}'
```

The API reference is available at <https://docs.second.tech>.

> [!WARNING]
> The token gives full control over the wallet. While barkd is down, for example during
> a restart or an update, any other local user can listen on its port, and `barkd-cli`
> then sends the token to that user. With
> [network namespace isolation](../configuration.md#network-namespace-isolation), barkd
> listens on its namespace's address, which no other local user can take.

## Restore a Bark wallet from the mnemonic

1. Set `services.barkd.createWallet = false;` and deploy.
2. Create the wallet from your mnemonic via the API. `echo` is a shell builtin,
   so the mnemonic doesn't appear in a process command line:
   ```shell
   echo '{"network": "signet", "mnemonic": "<your 12 words>"}' \
     | barkd-cli wallet/create -X POST --json @-
   ```
   With `chainSource = "bitcoind"`, also add `"birthday_height": <height>`.
