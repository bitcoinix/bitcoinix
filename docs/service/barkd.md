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
bitcoind instead (mainnet, signet or regtest):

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
The connections to [Nostr Wallet Connect](#nostr-wallet-connect) relays never use Tor
either.

## Wallet and backups

On first start, barkd creates a wallet with a fresh mnemonic, stored in
`/var/lib/barkd/mnemonic`. This needs the Ark server and the chain source to be
reachable. If the creation fails or is interrupted, barkd starts over on its next
start. Keep a copy of the mnemonic off the node.

[Backups](backups.md) include `/var/lib/barkd`, but not its wallet: barkd writes the
database `db.sqlite` while the backup runs, and the mnemonic could belong to another
wallet by the time the backup reads it. Before each backup, the `barkd-backup` unit
copies the mnemonic and writes a consistent copy of the database to
`/var/lib/barkd-backup/current`, which the backup includes. It checks that the mnemonic
belongs to the database. The backup fails if the wallet is incomplete: a mnemonic
without a database, a database without a mnemonic, a database without Bark's wallet
properties, or a mnemonic of another wallet. It also fails if barkd can't access
`/var/lib/barkd`. barkd doesn't start with a mnemonic but no
database; restore the database or [restore the wallet from the
mnemonic](#restore-a-bark-wallet-from-the-mnemonic) with the mnemonic moved out of
`/var/lib/barkd`.

Bark checks the spend states of its VTXOs with the Ark server only when it recovers a
wallet from the mnemonic, so the copy is only as current as the last backup. Restored
from an outdated copy, the wallet shows the VTXOs it spent after the backup as spendable
and can lack VTXOs it got after the backup, such as the outputs of refreshes. barkd also
refreshes VTXOs on its own before they expire, which spends them.
Restoring only the mnemonic (see below) instead recovers the VTXOs and their states
from the Ark server, which has to be trusted to report them completely and correctly.

So restore the copy only if barkd didn't run after the backup, for example to move the
wallet to a new node: stop barkd, then run the backup. Otherwise, restore from the
mnemonic. To move a wallet by its mnemonic alone, first wait until
`barkd-cli boards/pending` returns `[]`: Bark registers a board with the Ark server only
once its funding transaction has enough confirmations, and a restore from the mnemonic
misses a board the server doesn't know yet.

To restore the copy, deploy with `services.barkd.createWallet = false;`,
[move the current wallet aside](#move-a-bark-wallet-aside), then, as root:

```shell
install -o barkd -g barkd -m 600 <backup>/var/lib/barkd-backup/current/mnemonic /var/lib/barkd/mnemonic
install -o barkd -g barkd -m 600 <backup>/var/lib/barkd-backup/current/db.sqlite /var/lib/barkd/db.sqlite
systemctl start barkd
```

Backups leave out the NWC connections, which could belong to another wallet than the
copy. Apps connected via [NWC](#nostr-wallet-connect) need new connections to the
restored wallet.

### Move a Bark wallet aside

Before you restore a wallet, move the current one, if any, out of `/var/lib/barkd`.
Keep it until the restored wallet works: it may hold funds, and its database is the only
record of a board that the Ark server doesn't know yet. Its NWC connections in
`nwc.json` go with it, so that the old wallet's apps can't use the restored one, and so
do the temp files that an interrupted write of `nwc.json` leaves behind, which Bark
doesn't accept in the data dir of a new wallet. So
does the [REST API](#using-the-rest-api) token in `auth_token`, so that the old
wallet's API clients can't use the restored one either. Its database journals go with
it too, so that SQLite can't roll them back into the restored database. As root:

```shell
systemctl stop barkd
old=/root/barkd-wallet-$(date +%Y%m%d-%H%M%S)
mkdir -m 700 "$old"
find -H /var/lib/barkd -maxdepth 1 \( -name mnemonic -o -name 'db.sqlite*' -o -name nwc.json \
  -o -name '.nwc.json.temp.*.tmp' -o -name auth_token \) -exec mv -t "$old" {} +
```

barkd creates a new token when it starts, which `barkd-cli` uses. Give it to the API
clients that should use the restored wallet.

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
> a restart or an update, any other local user can listen on its port. `barkd-cli`
> therefore sends the token only if all listeners on the port belong to barkd's user.
> It checks this right before it connects. If barkd stops at that moment, a user who
> takes the port in between still receives the token. With
> [network namespace isolation](../configuration.md#network-namespace-isolation), barkd
> listens on its namespace's address, which no other local user can take.

## Nostr Wallet Connect

barkd can serve [Nostr Wallet Connect](https://github.com/nostr-protocol/nips/blob/master/47.md)
(NWC), which lets apps read the balance, create and pay invoices and list payments
through a Nostr relay. It stays off until you add a relay with `POST nwc/relays`. Then
`POST nwc/connections` creates a connection and returns the URI for the app. barkd keeps
the relays and connections in `/var/lib/barkd/nwc.json`.

> [!WARNING]
> barkd connects to the relays directly, also with `services.barkd.tor.proxy`. With
> `services.barkd.tor.enforce`, as in `secure-node.nix`, these connections fail.
> Without it, each relay learns your node's IP address. A connection may call every
> method, including `pay_invoice`, unless you set it to `false` in the connection's
> `methods`, and Bark sets no spending limit for it.

## Restore a Bark wallet from the mnemonic

1. Set `services.barkd.createWallet = false;` and deploy.
2. If `/var/lib/barkd/mnemonic` exists, barkd already has a wallet, for example one it
   created on its first start, and creating another fails with `Wallet already set`.
   [Move it aside](#move-a-bark-wallet-aside), then run `systemctl start barkd`. Bark
   would also refuse to create a wallet next to the old wallet's
   [NWC](#nostr-wallet-connect) connections or their temp files. Bark's `DELETE wallet`
   call would delete the wallet and also remove `config.toml`, so a wallet created
   before barkd restarts would use Bark's defaults instead of the module's settings.
3. Create the wallet from your mnemonic via the API. Enter the 12 words at the hidden
   prompt, separated by spaces. `read` and `printf` are shell builtins, so the mnemonic
   appears neither in the shell history nor in a process command line:
   ```shell
   read -rsp 'Mnemonic: ' mnemonic; echo
   printf '{"network": "signet", "mnemonic": "%s"}' "$mnemonic" \
     | barkd-cli wallet/create -X POST --json @-
   unset mnemonic
   ```
   Use your wallet's network. With `chainSource = "bitcoind"`, also add
   `"birthday_height": <height>`.
4. Check that Bark recovered the wallet's VTXOs from the Ark server. Bark recovers them
   after it creates the wallet. It resumes an unfinished recovery only when barkd starts
   and on `barkd-cli wallet/sync -X POST`.
   ```shell
   journalctl -u barkd -g 'Creating new bark Wallet|Recovery finished|no round participation|(WARN|ERROR).*([Rr]ecover|[Vv][Tt][Xx][Oo]|[Mm]ailbox|[Pp]articipation)'
   ```
   The recovery is done once your latest `Creating new bark Wallet` line is followed by
   `Recovery finished: recovered <n> spendable vtxos (…)`. If it isn't yet, run
   `barkd-cli wallet/sync -X POST` and check again. Every `WARN` or `ERROR` line after
   your latest creation means that funds may be missing, except the ones Bark retries
   until the recovery finishes: the ones that start with `Could not`, but don't end with
   `unknown to the server`, and the ones that say that the recovery resumes
   (`is not done`, `Recovery incomplete`, `already in progress`). A
   `no round participation` line after your latest creation also means that funds may
   be missing: Bark logs it at `INFO` level when the Ark server has no round
   participation for an unclaimed round output, and drops that output.
   If a line names VTXOs that are `not derivable from this seed within the gap limit`,
   first set a higher `vtxo_key_gap_limit` via `services.barkd.extraConfig` and deploy.
   To recover again, move the wallet aside as in step 2 and create it again (step 3).
