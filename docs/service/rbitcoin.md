# rbitcoin

[rbitcoin](https://github.com/rbitcoin-org/rbitcoin) is an **experimental**
Bitcoin full node written in Rust, with built-in Electrum and Esplora servers.
It is a separate implementation of the consensus rules, not a build of Bitcoin
Core. Run it as an extra node, or as mempool's node in place of bitcoind:

```nix
services.mempool.enable = true;
services.mempool.electrumServer = "rbitcoin";
```

Things to know before enabling it:

- **Ports.** rbitcoin's defaults are Bitcoin Core's (P2P 8333, RPC 8332,
  Electrum 50001). If bitcoind, electrs or fulcrum also run on the host
  without netns isolation (e.g. with `secure-node.nix`, which enables
  bitcoind), set `services.rbitcoin.port`, `rpc.port` and `electrum.port`
  to free ports; evaluation fails on a collision.
- **The RPC cookie is an admin credential.** rbitcoin has no restricted or
  read-only credential: anyone who can read the cookie (group `rbitcoinrpc`,
  which includes the mempool user) can call every method, including `stop`
  and `invalidateblock`. With bitcoind, mempool only holds a whitelisted
  `public` user, so a compromised mempool backend is a bigger risk here.
- **Own data directory.** rbitcoin keeps its own archive format
  (`services.rbitcoin.dataDir`, default `/var/lib/rbitcoin`) and cannot reuse
  bitcoind's blocks. A mainnet sync downloads and stores the whole chain again.
- **Upgrades can be one-way.** A new rbitcoin version may rewrite the data
  directory to a newer schema on its first start, and the older version then
  refuses to open it. Read the upstream release notes before an upgrade.
  0.10.0 rewrites a 0.7, 0.8 or 0.9 data directory to schema 31 in place,
  without a reindex, and 0.9 then refuses it. It also saves the peers file
  (`peers` in `dataDir`) in a format 0.9 replaces with an empty one, so copy
  that file before going back. Since 0.9.2, rbitcoin also asks for a re-sync
  of a store that connected an invalid re-spend during IBD under an earlier
  version.
- **Address index.** `services.rbitcoin.electrum.enable` turns on the
  scripthash index. It is built after the node reaches the tip, which takes
  several hours on mainnet, and the Electrum port only opens once it is ready.
  mempool already runs by then. Without
  [network namespace isolation](../configuration.md#network-namespace-isolation),
  any other local user who listens on the Electrum port first, or while
  rbitcoin restarts, sees the addresses looked up in the explorer and can
  answer with forged data. Enable it when other users have accounts on the
  host.
- **Esplora.** `services.rbitcoin.esplora.enable` serves the Esplora REST API
  on port 3002 (rbitcoin's own default, 3000, is RTL's). Like Electrum, it has
  no authentication. It opens once rbitcoin has caught up, and with
  `services.rbitcoin.shIndex` only once the address index has reached the
  tip. Its address and scripthash routes need that index, and unlike
  `electrum.enable`, `esplora.enable` does not turn `shIndex` on: without it,
  Esplora opens right after catch-up and those routes fail.
- **RPC.** With `services.rbitcoin.rpc.enable`, rbitcoin serves a Bitcoin Core
  compatible JSON-RPC subset over TCP. When rbitcoin opens the RPC port
  depends on its address index. On a fresh node, until the index is built
  (and always without `services.rbitcoin.shIndex`), it opens RPC as it
  starts, before the sync. Once the index exists, a restarted rbitcoin opens
  RPC only after it has caught up with the chain, which after a long downtime
  can take hours. Clients authenticate with the cookie at
  `/run/rbitcoin-rpc/rpc.cookie`, readable by group `rbitcoinrpc`. The
  `rbitcoin-rpc-cookie` service publishes it there only after rbitcoin's own
  process holds the RPC port, and removes it when rbitcoin stops or loses the
  port. Without netns isolation, any local user could listen on the port
  before rbitcoin does, and a client would send that listener the cookie. So
  mempool waits for the cookie in its start script (after a restart, until
  rbitcoin has caught up; `systemctl status mempool` shows it waiting), and
  as it keeps the cookie it has read, it stops when the cookie is removed and
  starts again to wait for the next one. The cookie changes on every start.
  The operator's `rbitcoin-cli` uses the unix socket in `dataDir`, which
  rbitcoin opens together with the RPC port: after a restart, `rbitcoin-cli`
  gets no answer until rbitcoin has caught up. Run as root, it connects as
  the `rbitcoin` user.
- **Network.** rbitcoin syncs the deployment's network,
  `services.bitcoind.network`, unless `services.rbitcoin.network` is set.
  mempool on rbitcoin labels blocks with the deployment's network, so
  evaluation fails if the two differ.
- **Tor.** With `services.rbitcoin.tor.proxy` (enabled by `secure-node.nix`),
  all P2P connections, including DNS seed lookups and `connect` peers, go
  through Tor. Tor refuses connections to local and private addresses, so
  evaluation fails if `services.rbitcoin.connect` lists one (like a local
  bitcoind, at `127.0.0.1` or its netns address). To sync from such a peer,
  set `services.rbitcoin.tor.proxy = false;`. With `connect` set, rbitcoin
  makes no other connections. A peer on another host of your network also
  needs `services.rbitcoin.tor.enforce = false;`, which otherwise allows only
  local addresses.
- **Large addresses.** `services.rbitcoin.maxShCreates` (default 10000)
  refuses unpaged history and balance queries for scripts with more outputs,
  so mempool cannot show such addresses. Each of these queries loads every
  output: on a mainnet node with 4 GiB RAM, scripts with 100k outputs took up
  to about a minute and 2 GiB, and some scripts have millions. Raise the cap
  only with RAM to spare.
- **Network isolation.** With `nix-bitcoin.netns-isolation.enable`, rbitcoin
  runs in its own network namespace. Services that should reach it list
  `rbitcoin` in their `connections` (mempool does this automatically). If
  `services.rbitcoin.connect` points at a local bitcoind, also set
  `nix-bitcoin.netns-isolation.services.rbitcoin.connections = [ "bitcoind" ];`.
