#### `tor.proxy` needs the Tor client

bitcoinix now derives a service's SOCKS proxy from `services.tor.client.socksListenAddress`
only while the Tor client is enabled (`services.tor.enable` and `services.tor.client.enable`)
and `services.tor.settings.SOCKSPort` includes that address.
The `enable-tor` and `secure-node` presets enable the Tor client. Without it:

- A service with `tor.proxy = true` fails evaluation. Enable the Tor client with
  `services.tor = { enable = true; client.enable = true; };`, or set `tor.proxy = false;`
  for the service.
- To use a Tor SOCKS proxy outside `services.tor`, set the service's proxy option
  explicitly: `services.bitcoind.proxy`, `services.clightning.proxy` (also used by
  CLBOSS and trustedcoin), `services.lnd.tor-socks` or
  `services.unbeholden-lnurl.settings.outbound_proxy`.
  Mempool and Orchard have no such option. For them, set `tor.proxy = false;` and
  configure the proxy in `services.mempool.settings.SOCKS5PROXY` or Orchard's
  `TOR_PROXY_SERVER` environment variable.
- BTCPay Server's `socksendpoint` points at a closed port, so its connections to onion
  addresses fail: payouts to onion Lightning Addresses or LNURLs, a Lightning node at an
  onion address and onion Payjoin endpoints. If a Tor SOCKS proxy outside `services.tor`
  listened at `services.tor.client.socksListenAddress`, BTCPay Server used it before.
  Enable the Tor client to keep these connections.

If you replaced `services.tor.settings.SOCKSPort` with `lib.mkForce`, keep an entry that
listens on `services.tor.client.socksListenAddress`: its port with the same address, or with
the wildcard address of its family (`0.0.0.0` for IPv4, `[::]` for IPv6). Otherwise
services that use Tor's SOCKS port fail evaluation.

CLBOSS's `torify` wrapper now uses `services.clightning.proxy`, like Core Lightning and
trustedcoin, instead of `services.tor.client.socksListenAddress`. If you set
`services.clightning.proxy`, CLBOSS uses it too, and it must be an IPv4 address.
