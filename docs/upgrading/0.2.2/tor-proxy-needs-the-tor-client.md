#### `tor.proxy` needs the Tor client

bitcoinix now derives a service's SOCKS proxy from `services.tor.client.socksListenAddress`
only while the Tor client is enabled (`services.tor.enable` and `services.tor.client.enable`).
The `enable-tor` and `secure-node` presets enable the Tor client. Without it:

- A service with `tor.proxy = true` whose proxy option isn't set fails evaluation.
  Enable the Tor client with `services.tor = { enable = true; client.enable = true; };`,
  or set `tor.proxy = false;` for the service.
- To use a Tor SOCKS proxy outside `services.tor`, set the service's proxy option
  explicitly: `services.bitcoind.proxy`, `services.clightning.proxy` (also used by
  CLBOSS and trustedcoin), `services.lnd.tor-socks` or
  `services.unbeholden-lnurl.settings.outbound_proxy`.
  Mempool, Orchard and barkd have no such option. For them, set `tor.proxy = false;` and
  configure the proxy in `services.mempool.settings.SOCKS5PROXY` or Orchard's
  `TOR_PROXY_SERVER` environment variable. For barkd, set `socks5_proxy` in
  `services.barkd.extraConfig` and `ALL_PROXY` and `NO_PROXY` in
  `systemd.services.barkd.environment`, as
  [modules/barkd.nix](https://github.com/bitcoinix/bitcoinix/blob/master/modules/barkd.nix)
  does with `tor.proxy`, with a proxy URL such as `socks5h://127.0.0.1:9050`.
- BTCPay Server's `socksendpoint` points at a closed port, so its connections to onion
  addresses fail: payouts to onion Lightning Addresses or LNURLs, a Lightning node at an
  onion address and onion Payjoin endpoints. If a Tor SOCKS proxy outside `services.tor`
  listened at `services.tor.client.socksListenAddress`, BTCPay Server used it before.
  Enable the Tor client to keep these connections.

lnd with `tor.proxy` and `services.lnd.tor-socks = null;` used lnd's default proxy
`localhost:9050`, also when Tor's SOCKS port was elsewhere. This now fails evaluation.
Remove the `null` setting to use Tor's SOCKS port, or set `services.lnd.tor-socks` to
the proxy explicitly, such as `"127.0.0.1:9050"`.

These checks cover only the proxy that bitcoinix derives from Tor's SOCKS port. Setting
`services.bitcoind.proxy` or `services.clightning.proxy` to `null` turns that service's
proxy off, also with `tor.proxy = true` and with or without the Tor client. bitcoind and
Core Lightning then get no `proxy` setting, and bitcoind connects to its peers without Tor
unless `tor.enforce` blocks these connections. With `tor.proxy = true`, Core Lightning
doesn't start then: `services.clightning.always-use-proxy` defaults to `tor.proxy` and needs
a proxy, so lightningd exits with `--always-use-proxy needs --proxy`. Remove such a `null` setting to use Tor's
SOCKS port. Set `services.clightning.always-use-proxy = false;` only if Core Lightning
should connect without Tor, while its plugins CLBOSS and trustedcoin use Tor's SOCKS port.

If Tor binds its SOCKS port itself (`services.tor.client.socksListenAddress.unix = null;`)
and you replaced `services.tor.settings.SOCKSPort` with `lib.mkForce` or set SocksPort
lines with another key in `services.tor.settings`, such as `SocksPort`, keep a SocksPort
line that listens on `services.tor.client.socksListenAddress`: its port with the same
address, or with the wildcard address of its family (`0.0.0.0` for IPv4, also for an
IPv4-mapped address like `[::ffff:127.0.0.1]`, and `[::]` for IPv6). Otherwise services that
use Tor's SOCKS port and BTCPay Server fail evaluation. Without any SocksPort line in the
torrc, Tor listens on its default port `127.0.0.1:9050` only. These services also fail
evaluation if:

- a SocksPort value has a host name, is quoted or has text that bitcoinix can't read. Write each
  value as a port or as a numeric address and port, such as `127.0.0.1:9150`, optionally
  followed by flags.
- a SocksPort line has port 0 next to other SocksPort lines, or flags that Tor refuses, such
  as an invalid `SessionGroup` or `GroupWritable` on a TCP port. Tor then doesn't start.
- `services.tor.settings` assigns a value to `SocksPortLines`, which Tor refuses, so Tor
  doesn't start. Set the SocksPort lines with `services.tor.settings.SOCKSPort` instead.
- `services.tor.settings` has a `%include` setting. bitcoinix can't check the SocksPort lines
  of included files, so set them in `services.tor.settings`.
- a value in `services.tor.settings`, or an onion service's settings or path, ends a line
  with a backslash that no `#` comes before, which makes Tor read the next line as part of
  it. Remove the backslash.

CLBOSS's `torify` wrapper now uses `services.clightning.proxy`, like Core Lightning and
trustedcoin, instead of `services.tor.client.socksListenAddress`. If you set
`services.clightning.proxy`, CLBOSS uses it too, and it must be an IPv4 address.
