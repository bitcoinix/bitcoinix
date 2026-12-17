#### rbitcoin service (experimental)

New service: [rbitcoin](../../service/rbitcoin.md) 0.10.0, an experimental Bitcoin full node
in Rust with built-in Electrum and Esplora servers. It runs beside bitcoind, in its own
data directory; enabling it changes no other service.

- Turn it on with `services.rbitcoin.enable = true;`.
- mempool can use it as its backend: `services.mempool.electrumServer` now takes
  `"rbitcoin"` besides `"electrs"` (the default) and `"fulcrum"`. With `"rbitcoin"`,
  mempool uses rbitcoin as both its node and its Electrum server and enables it for you;
  it no longer turns on bitcoind's `txindex` or electrs (so bitcoind can be pruned), and
  gets no bitcoind RPC user. mempool calls rbitcoin's RPC through rbitcoin's unix socket,
  with a patch that adds `CORE_RPC.SOCKET` to the mempool backend, and not over TCP.
  Existing mempool setups keep electrs and are unchanged.

Read [the service notes](../../service/rbitcoin.md) first: RPC access to rbitcoin is
admin access.
