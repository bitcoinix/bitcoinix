#### rbitcoin.space service (experimental)

New service: [rbitcoin.space](../../service/rbitcoin-space.md) 0.6.0, a block explorer for
rbitcoin with a live mempool, projected blocks, mining pages and an Esplora-compatible
API.

- Turn it on with `services.rbitcoin-space.enable = true;`.
- It requires rbitcoin as its backend and enables [rbitcoin](../../service/rbitcoin.md) for
  you, with its Electrum and Esplora servers, and calls rbitcoin's RPC through its unix
  socket. It doesn't run on bitcoind or electrs.
  It needs rbitcoin 0.10.0 or later, and evaluation fails if `services.rbitcoin.package`
  is older.
- It is separate from mempool and works with any `services.mempool.electrumServer`.
- `services.rbitcoin.esplora` is new and serves rbitcoin's Esplora REST API on port 3002.
- It runs only while rbitcoin's own process holds its Esplora and Electrum ports. On
  a fresh node it starts after the sync and the address index build, since rbitcoin opens
  Esplora and Electrum only once the index has reached the tip.
- Its store in `services.rbitcoin-space.dataDir` keeps block audits, mempool history and
  replacements that no backfill rebuilds, and the backups leave it out. See the
  [service notes](../../service/rbitcoin-space.md) to back it up and restore it as the
  service user.
