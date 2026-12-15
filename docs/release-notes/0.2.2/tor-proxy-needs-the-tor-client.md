#### `tor.proxy` needs the Tor client

Services with `tor.proxy = true` and BTCPay Server used Tor's SOCKS port,
`services.tor.client.socksListenAddress`, also when the Tor client was disabled and Tor
didn't listen on it. Now `tor.proxy` fails evaluation unless the Tor client
(`services.tor.enable` and `services.tor.client.enable`) is enabled, or the service's
proxy option is set explicitly. `services.bitcoind.proxy` or `services.clightning.proxy`
set to `null` still turns that service's proxy off, also with `tor.proxy`, and Core Lightning
then doesn't start unless `services.clightning.always-use-proxy` is disabled, which `tor.proxy` enables by default. When Tor binds
its SOCKS port itself, a SocksPort line of the torrc that NixOS generates from
`services.tor.settings` must also listen on that address, and the torrc must have no `%include` line, no line that a backslash continues, no SocksPort
value that bitcoinix can't read and no SocksPort or SocksPortLines line that Tor refuses, such as port 0 next to others. Without the Tor client, BTCPay Server's SOCKS endpoint is a closed port,
so its connections to onion addresses fail before they leave the host. CLBOSS's `torify` wrapper now uses
`services.clightning.proxy`, like Core Lightning, and lnd with `tor.proxy` needs
`tor-socks`. The `enable-tor` and `secure-node`
presets enable the Tor client. See
[Upgrading to config version 0.2.2](../../upgrading/0.2.2/tor-proxy-needs-the-tor-client.md).
