#### IP address, range, host and port option types

`config.nix-bitcoin.lib.types` extends the address types added earlier in 0.2.2
with validation for IP addresses (`ipAddress`, normalizing bracketed IPv6 such
as `[::1]` to bare `::1`), IP/CIDR ranges (`ipAddressOrRange`), numeric
endpoints (`ipAddressWithPort`), host names and hosts (`hostname`, `host`,
`hostWithPort`), and fixed TCP ports (`nonZeroPort`, 1–65535).

Service modules now validate their listen addresses, service ports, RPC/proxy/client
allowlists (including Unbeholden LNURL payments clients), SOCKS proxy endpoints,
LND certificate IPs, Unbeholden Wallet allowed hosts, Bitcoin Core peer/RPC hosts
and `addnodes`, and the WireGuard `/24` subnet prefix during evaluation.
Services that join a listen address with a port (`bitcoind`, `clightning`,
`electrs`, `fulcrum`, `mempool.frontend` and `unbeholden-lnurl`) also bracket
IPv6 addresses automatically. `torify` and Mempool respect custom Tor SOCKS
ports. Mempool supports IPv6 SOCKS listeners; `torify` (used by CLBOSS with Tor)
requires IPv4 and rejects IPv6 during evaluation. LNURL SOCKS URLs preserve
optional authentication/stream-isolation credentials, and Bitcoin Core
`addnodes` preserves explicit port zero for I2P destinations.
Local Bitcoin Core peer and RPC listeners reject host names during evaluation;
the remote-node preset still accepts them for client connections.
Affected configurations receive a 0.2.2 migration notice for the stricter types.
LND includes the RPC host in the generated TLS certificate, using a DNS
subject alternative name when `services.lnd.rpcAddress` is a host name.
See [Upgrading to config version 0.2.2](../../upgrading/0.2.2/ip-option-types.md).
