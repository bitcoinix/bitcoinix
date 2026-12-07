# rbitcoin

[rbitcoin](https://github.com/rbitcoin-org/rbitcoin) is an **experimental**
Bitcoin full node written in Rust, with built-in Electrum and Esplora servers.
It is a separate implementation of the consensus rules, not a build of Bitcoin
Core. Run it as an extra node, or as mempool's node in place of bitcoind:

```nix
services.mempool.enable = true;
services.mempool.electrumServer = "rbitcoin";
# Next to a local bitcoind (e.g. with `secure-node.nix`) without netns
# isolation, which listens on 8333; see "Ports" below
services.rbitcoin.port = 28334;
```

Things to know before enabling it:

- **Ports.** rbitcoin's defaults are Bitcoin Core's (P2P 8333, RPC 8332,
  Electrum 50001). If bitcoind, electrs or fulcrum also run on the host
  without netns isolation (e.g. with `secure-node.nix`, which enables
  bitcoind), set `services.rbitcoin.port`, `rpc.port` and `electrum.port`
  to free ports. Evaluation fails when two listeners in the same network
  namespace take the same port and address, whatever their protocols:
  rbitcoin's own, and those of bitcoind (P2P, RPC and ZMQ), electrs and
  fulcrum. With netns isolation, each service listens in its own namespace,
  and the defaults don't collide. A remote node's address (the
  `bitcoind-remote.nix` preset) is no local listener. The IPv6 wildcard `::`
  takes the IPv4 addresses too, unless
  `boot.kernel.sysctl."net.ipv6.bindv6only"` is set (on the host only: a
  network namespace starts with 0). A ZMQ endpoint with a name binds one
  IPv4 address (`lo` and `localhost` are 127.0.0.1); for another name the
  address isn't known at evaluation, so only a wildcard counts as taking it.
- **RPC access is admin access.** rbitcoin has no restricted or read-only
  credential: anyone in group `rbitcoinrpc` (the operator, mempool and
  rbitcoin.space), who can connect to the RPC unix socket and read the RPC
  cookie, can call every method, including `stop` and `invalidateblock`.
  With bitcoind, mempool holds its own `mempool` RPC user, whitelisted to the
  `public` methods and `gettxoutsetinfo`, so a compromised mempool backend
  is a bigger risk here.
- **Own data directory.** rbitcoin keeps its own archive format
  (`services.rbitcoin.dataDir`) and cannot reuse bitcoind's blocks. A mainnet
  sync downloads and stores the whole chain again. The default keeps one
  store per network: `/var/lib/rbitcoin` on mainnet,
  `/var/lib/rbitcoin-<network>` otherwise, so switching `network` starts
  from that network's own directory instead of failing with
  `Wrong datadir for network?`.
  Use dedicated directories for both the node and its archive. The module
  changes their ownership and permissions. On a second disk mounted at
  `/mnt`, use a subdirectory such as `/mnt/rbitcoin`, not `/mnt` itself.
- **Splitting the archive.** `services.rbitcoin.coldDataDir` puts the large,
  rarely read files (the witness archive and its transaction and input
  tables) in a second directory, e.g. on slower storage. rbitcoin does not
  move them for you: stop the node, move the existing files from the hot
  directory's `store/` subdirectory to the cold one's, then set the option.
  Starting with the archive still in the hot directory fails. The cold
  directory belongs to the same chain as the hot store, so don't share it
  between networks. Afterwards
  `store/seqsigwit.reloc` in the hot directory records the split and
  rbitcoin refuses to start without `coldDataDir`, so undoing it means
  moving the files back and deleting that marker. The
  [upstream operations guide](https://github.com/rbitcoin-org/rbitcoin/blob/v0.10.3/docs/operator/operations.md)
  lists the exact files.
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
  answer with forged data. If the port is occupied when rbitcoin tries to
  open it, the node exits and systemd repeatedly restarts it until the port
  is free. Enable namespace isolation on shared hosts.
- **Esplora.** `services.rbitcoin.esplora.enable` serves the Esplora REST API
  on port 3002 (rbitcoin's own default, 3000, is RTL's). Like Electrum, it has
  no authentication. It opens once rbitcoin has caught up, and with
  `services.rbitcoin.shIndex` only once the address index has reached the
  tip. Its address and scripthash routes need that index, and unlike
  `electrum.enable`, `esplora.enable` does not turn `shIndex` on: without it,
  Esplora opens right after catch-up and those routes fail.
- **RPC.** rbitcoin always serves its Bitcoin Core compatible JSON-RPC subset
  on the unix socket `/run/rbitcoin-rpc-socket/rpc.sock`
  (`services.rbitcoin.rpcSocket`), for group `rbitcoinrpc`, without a
  credential. The operator's `rbitcoin-cli`, mempool and rbitcoin.space use
  it. Only rbitcoin can create the socket in its directory, so its clients
  can't reach another local user's listener instead. When rbitcoin opens RPC depends on its
  address index. On a fresh node, until the index is built (and always
  without `services.rbitcoin.shIndex`), it opens RPC as it starts, before the
  sync. Once the index exists, a restarted rbitcoin opens RPC only after it
  has caught up with the chain, which after a long downtime can take hours.
  Until then, `rbitcoin-cli` gets no answer and mempool shows no new blocks.
  Run as root, `rbitcoin-cli` connects as the `rbitcoin` user.
- **RPC over TCP.** With `services.rbitcoin.rpc.enable`, rbitcoin also serves
  RPC on a TCP port, for clients that can't use the socket. Clients
  authenticate with the cookie at `/run/rbitcoin-rpc/rpc.cookie`, readable by
  group `rbitcoinrpc`, which changes on every start. Without netns
  isolation, any local user could listen on the port while rbitcoin doesn't,
  and a client would send that listener the cookie. So the
  `rbitcoin-rpc-cookie` service publishes it only while rbitcoin's own
  process holds the port, and removes it when rbitcoin stops, and within
  about 5 seconds when rbitcoin closes the port while it keeps running. A
  client that keeps the cookie can still send it to the port in those
  seconds, so local clients should use the socket: mempool and rbitcoin.space
  don't use the TCP port, and don't enable it.
- **Network.** rbitcoin syncs the deployment's network,
  `services.bitcoind.network`, unless `services.rbitcoin.network` is set.
  mempool on rbitcoin labels blocks with the deployment's network, so
  evaluation fails if the two differ.
- **Tor.** With `services.rbitcoin.tor.proxy` (enabled by `secure-node.nix`),
  all P2P connections, including DNS seed lookups and `connect` peers, go
  through Tor. It needs Tor's client (`services.tor.enable` and
  `services.tor.client.enable`, set by the Tor presets), or evaluation fails.
  With the default SOCKS relay, rbitcoin stops when Tor's SOCKS socket unit
  stops, so it never dials a port that another local user could take. With
  the opt-out `services.tor.client.socksListenAddress.unix = null`, Tor binds
  the port itself, rbitcoin keeps running when Tor stops, and the port is free
  until Tor starts again. Tor refuses connections to local and private
  addresses, so evaluation fails if `services.rbitcoin.connect` lists one
  (like a local bitcoind, at `127.0.0.1` or its netns address). To sync from
  such a peer, set `services.rbitcoin.tor.proxy = false;`. A peer on another
  host of your network also needs `services.rbitcoin.tor.enforce = false;`,
  which otherwise allows only local addresses.

  Once caught up, `connect` limits regular outbound connections to the
  listed peers. During catch-up, rbitcoin may fill unused connection slots
  with peers from its address book, including saved peers. With the Tor
  proxy enabled, rbitcoin can still broadcast locally submitted transactions
  to up to two other peers from its address book. It also accepts incoming
  connections unless you set `services.rbitcoin.listen = false;`.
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
