#### lnd, BTCPay Server and clnrest work with IPv6 addresses

lnd now listens on an IPv6 `services.lnd.address` or `restAddress`, and reaches bitcoind's
RPC at an IPv6 `services.bitcoind.rpc.address`. lnd's ZMQ client can't use IPv6, so with an
IPv6 RPC address, set `services.bitcoind.zmqpubrawblock` and `zmqpubrawtx` to IPv4 addresses,
like `tcp://127.0.0.1:28332` and `tcp://127.0.0.1:28333` for bitcoind on this node. Otherwise
evaluation fails. BTCPay Server reaches lnd's REST API at an IPv6 address, and clnrest starts
with one. clnrest's certificate still has no entry for an IPv6 address, so only clients that
don't check the certificate's address, like RTL, which pins the certificate, can reach clnrest
over IPv6.

Onion services now forward to a service's IPv6 address. Before, Tor read a target like
`::1:9735` as an address without a port and forwarded to the wrong address.
