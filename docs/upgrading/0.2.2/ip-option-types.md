#### IP address, range, host and port option types

If evaluation reports an invalid IP, range, host, proxy or port option, check
the value it names. Write IPv4 addresses as four decimal octets without leading
zeros, omit IPv6 zone IDs such as `%eth0`, and give each address or CIDR range
its own list entry.

- **Service listen addresses**: All service listen address options
  (`nbxplorer`, `mempool`, `mempool.frontend`, `unbeholden-wallet`,
  `cdk-mintd`, `clightning`, `electrs`, `fulcrum`, `lnd`, `lnd.restAddress` and
  `unbeholden-lnurl`, joining `btcpayserver`, `clnrest`, `orchard` and `rtl`)
  now use a single numeric IP type. Bare IPv4, bare IPv6 and bracketed IPv6
  (normalized to bare) are all accepted; host names such as `localhost` fail
  evaluation.
- **Allowlists and ranges**: `services.bitcoind.rpc.allowip`,
  `services.bitcoind.rest.localSources`,
  `services.unbeholden-lnurl.settings.trusted_proxies`,
  `services.unbeholden-lnurl.settings.payments.clients.<name>.allowed_ips` and
  `services.unbeholden-wallet.allowedClients` accept individual IPv4/IPv6
  addresses and CIDR ranges such as `192.0.2.0/24` and `2001:db8::/64`. Convert
  any explicit netmask in `bitcoind.rpc.allowip` (such as `192.0.2.0/255.255.255.0`)
  to CIDR notation (`192.0.2.0/24`). Unbeholden Wallet also accepts systemd's
  `any`, `localhost`, `link-local` and `multicast` groups.
- **Proxy endpoints & Tor SOCKS listener**: `services.clightning.proxy` and
  `services.lnd.tor-socks` require a numeric `ip:port` such as `127.0.0.1:9050`
  or `[::1]:9050` (port `1`–`65535`). `services.unbeholden-lnurl.settings.outbound_proxy`
  accepts `socks5://127.0.0.1:9050` or `socks5://[::1]:9050`, with optional
  credentials such as `socks5://user:password@127.0.0.1:9050` for authentication
  or Tor stream isolation. Percent-encode reserved characters in credentials
  (for example `%40` for `@`). For services using
  the NixOS Tor client, set `services.tor.client.socksListenAddress` to a fixed
  TCP port and numeric address with brackets around IPv6 (e.g.
  `{ addr = "[::1]"; port = 9150; }`), since NixOS writes the address into
  `SOCKSPort` verbatim. The `torify` wrapper used by CLBOSS with Tor requires
  an **IPv4** SOCKS proxy in `services.clightning.proxy`. By default, that's the
  Tor SOCKS listener, so use an IPv4 one, such as `{ addr = "127.0.0.1"; port = 9150; }`.
  The pinned torsocks cannot redirect IPv4 sockets to an IPv6 proxy, even
  with `TORSOCKS_ENABLE_IPV6=1`; IPv6 now fails evaluation when this wrapper
  is used. Native SOCKS clients such as Mempool can still use IPv6.
- **Hosts, certificate IPs & WireGuard subnet**:
  `services.lnd.certificate.extraIPs` takes numeric IP addresses; put DNS names
  in `services.lnd.certificate.extraDomains`. `services.lnd.rpcAddress`,
  `services.bitcoind.address` and `services.bitcoind.rpc.address` take a
  numeric IP or host name without a port. A **local Bitcoin Core daemon**
  requires numeric IPs for `rpc.address` and for `address` when `listen` or
  `listenWhitelisted` is enabled. Replace local listener names such as
  `localhost` with `127.0.0.1` or `::1`; the `bitcoind-remote.nix` preset still
  accepts host names for remote client connections. `services.bitcoind.addnodes` accepts
  those with an optional `:port` (for `.b32.i2p` peers, omit the port or use `:0`).
  bitcoinix adds `services.lnd.rpcAddress` to the generated TLS certificate as
  an IP or DNS SAN. `services.unbeholden-wallet.allowedHosts` takes host names
  without a port. `nix-bitcoin.wireguard.subnet` takes the first three decimal
  octets of the `/24` network (e.g. `"10.10.0"`).
- **Fixed TCP ports**: All bitcoinix service port options (including explicit
  onion service `externalPort` and SSHFS replication port) now require an
  integer from `1` to `65535`. If any port was set to `0`, remove the override
  to use its default or choose a non-zero port.
