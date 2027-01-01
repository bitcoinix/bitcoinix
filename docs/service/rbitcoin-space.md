# rbitcoin.space

[rbitcoin.space](https://github.com/smolcars/rbitcoin-space) is a block explorer for
[rbitcoin](rbitcoin.md): blocks, transactions, addresses, the live mempool with projected
blocks and fee recommendations, mining pools and block audits, and an Esplora-compatible
API. It is **experimental**, like rbitcoin.

```nix
services.rbitcoin-space.enable = true;
```

This enables rbitcoin with its JSON-RPC, Electrum and Esplora servers and its address
index, on the network set by `services.rbitcoin.network` (mainnet, signet, testnet4 or
regtest), which defaults to the deployment's `services.bitcoind.network`.
It needs rbitcoin 0.10.0 or later, and evaluation fails if `services.rbitcoin.package` is
older. The explorer listens on localhost. Connect through an SSH tunnel, then open
`http://localhost:60847`:

```
ssh -L 60847:127.0.0.1:60847 operator@bitcoin-node
```

With `netns-isolation`, use the address from
`nodeinfo | jq -r '.["rbitcoin-space"].local_address'` instead. To reach it through Tor,
set `nix-bitcoin.onionServices.rbitcoin-space.enable = true;` and find the address with
`nodeinfo`.

Things to know:

- **First sync.** The explorer serves nothing while rbitcoin syncs. On a fresh node rbitcoin
  opens its RPC at once, but its Esplora and Electrum servers only once the address
  index has reached the tip, several hours after the sync on mainnet. The explorer reads
  blocks, transactions and address histories from Esplora and stores the blocks, and
  until rbitcoin listens there, any other local user could, and serve forged data on the
  public site. So `rbitcoin-space` waits until rbitcoin's own process holds its Esplora
  and Electrum ports before it starts the explorer (`systemctl status rbitcoin-space`
  shows it waiting, and `rbitcoin-space-servers` watches the ports), and stops when
  rbitcoin no longer holds them, even while its process keeps running. On a fresh mainnet node,
  the site is down for rbitcoin's whole sync plus the index build, and after every
  restart until rbitcoin has caught up and opened Esplora again. The explorer reports
  ready (`curl http://localhost:60847/readyz`) once rbitcoin's RPC answers and its
  Electrum server is up (with `netns-isolation`, use the `local_address` from
  `nodeinfo`).
- **Network isolation.** The watch above checks every 5 seconds. Enable
  [network namespace isolation](../configuration.md#network-namespace-isolation) when
  other users have accounts on the host, as for [rbitcoin](rbitcoin.md): it also covers the
  seconds after rbitcoin loses a port, where another user could take it before systemd
  stops the explorer, and rbitcoin's other clients.
- **RPC.** The explorer calls rbitcoin's RPC through rbitcoin's unix socket, not its TCP
  port, which another local user could take, with a patch that lets `<NET>_RPC_HOST`
  name a socket. So it joins group `rbitcoinrpc`, and that is admin access (see
  [rbitcoin](rbitcoin.md)), although the explorer only calls read methods and relays
  transactions through Esplora. It stops and starts with rbitcoin: `systemctl restart
  rbitcoin` also restarts `rbitcoin-space`, stopping rbitcoin stops it, and after a crash
  it comes back once rbitcoin holds its ports again.
- **No authentication.** The explorer is a public website. It rate-limits each client, and
  `POST /api/tx` relays transactions to the node (turn it off with
  `services.rbitcoin-space.broadcast = false`). Behind a reverse proxy, set
  `TRUSTED_PROXY_HEADER` and `TRUSTED_PROXIES` in `services.rbitcoin-space.settings`, or
  every visitor shares the proxy's limit. Through the onion service, all visitors arrive
  from Tor's address and share one limit. Tor adds no client address header and passes on
  the one a visitor sends. So while the onion service points at the explorer, do not list
  loopback (`127.0.0.1`, `::1`) in `TRUSTED_PROXIES`, as a proxy on the same host would
  need: without `netns-isolation`, onion visitors also connect from loopback, so each
  could pick its own address through the header, and `CLIENT_MAX_CONNECTIONS` does not
  apply to a trusted proxy's connections, so one Tor client could take all of the
  explorer's connections (`MAX_CONNECTIONS`, 1024). With `netns-isolation`, the same
  holds for the bridge address, `nix-bitcoin.netns-isolation.bridgeIp`
  (`169.254.<addressblock>.10`): Tor runs in the host's namespace, so onion visitors
  connect from it, and so does a reverse proxy on the host. Listing it is the same as
  listing loopback without `netns-isolation`. Only a proxy in a namespace of its own,
  like nginx, connects from an address of its own.
- **Data.** Give `services.rbitcoin-space.dataDir` (default `/var/lib/rbitcoin-space`)
  its own directory separate from rbitcoin and bitcoind. The explorer takes ownership
  of the directory and sets its permissions to `0700`. It holds a
  SQLite store, `<network>.sqlite` (e.g. `mainnet.sqlite`). A backfill fills its block
  rows and keeps the node about half busy while it runs (`BACKFILL_BUSY_PERCENT`,
  default 50). Only those block rows come back if the file is lost. The block audits,
  the mempool history and the replacement record are recorded as blocks and
  transactions arrive, and are lost for good with the file. The
  [backups](backups.md) do not include `dataDir`. To keep that history, back the store
  up with `sqlite3` (package `sqlite`). Its own backup command gives a consistent copy
  while the explorer runs, unlike copying the file, whose recent writes are still in
  `mainnet.sqlite-wal`. Run it, and the restore, as the service user, not as root: the
  explorer owns `dataDir`, and if it is compromised it can replace `mainnet.sqlite` with a
  symlink to a system file, which root would read from or write to. `runuser` passes on
  root's environment, which the explorer could read in `/proc` while the command runs, so
  `env -i` clears it first. The backup goes to a directory that user can write, here
  `/var/backup/rbitcoin-space`. The explorer can change files there as well, so copy the
  backup elsewhere as that user too:

  ```
  install -d -m 700 -o rbitcoin-space -g rbitcoin-space /var/backup/rbitcoin-space
  env -i PATH="$PATH" runuser -u rbitcoin-space -- \
    sqlite3 -readonly /var/lib/rbitcoin-space/mainnet.sqlite \
    '.backup /var/backup/rbitcoin-space/mainnet.sqlite'
  ```

  To restore, stop `rbitcoin-space`, delete the store with its `-wal` and `-shm` files,
  copy the backup in its place and start the service:

  ```
  systemctl stop rbitcoin-space
  env -i PATH="$PATH" runuser -u rbitcoin-space -- rm -f /var/lib/rbitcoin-space/mainnet.sqlite \
    /var/lib/rbitcoin-space/mainnet.sqlite-wal /var/lib/rbitcoin-space/mainnet.sqlite-shm
  env -i PATH="$PATH" runuser -u rbitcoin-space -- cp /var/backup/rbitcoin-space/mainnet.sqlite \
    /var/lib/rbitcoin-space/mainnet.sqlite
  systemctl start rbitcoin-space
  ```

  See upstream's
  [DEPLOY.md](https://github.com/smolcars/rbitcoin-space/blob/v0.6.0/docs/DEPLOY.md#the-data-directory).
  The store's migrations are one-way: an older rbitcoin.space refuses a store that a
  newer one migrated (`store_open_failed`). So back the store up before an upgrade, and
  to downgrade, restore the backup made before the upgrade. Emptying `dataDir` also
  works, but loses the history above.
- **Load on the node.** The live mempool polls the node about once a second, about 150 MB
  a minute of RPC traffic on mainnet. `services.rbitcoin-space.mempool = false` turns it
  off, along with the projected blocks and fee recommendations.
- **Other settings.** `services.rbitcoin-space.settings` takes the explorer's environment
  variables, documented in
  [CONFIG.md](https://github.com/smolcars/rbitcoin-space/blob/v0.6.0/docs/CONFIG.md). They
  are copied to the world-readable Nix store. Lightning gossip and the Ark pages connect to
  the internet, so they fail with `services.rbitcoin-space.tor.enforce`, which
  `secure-node.nix` sets.
