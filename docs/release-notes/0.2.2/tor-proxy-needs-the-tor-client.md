#### `tor.proxy` needs the Tor client

Services with `tor.proxy = true` and BTCPay Server used Tor's SOCKS port,
`services.tor.client.socksListenAddress`, also when the Tor client was disabled and Tor
didn't listen on it. Now `tor.proxy` fails evaluation unless the Tor client
(`services.tor.enable` and `services.tor.client.enable`) is enabled and
`services.tor.settings.SOCKSPort` includes that address, or the service's proxy option is
set explicitly. Without the Tor client, BTCPay Server's SOCKS endpoint is a closed port,
so its connections to onion addresses fail before they leave the host. CLBOSS's `torify` wrapper now uses
`services.clightning.proxy`, like Core Lightning. The `enable-tor` and `secure-node`
presets enable the Tor client. See
[Upgrading to config version 0.2.2](../../upgrading/0.2.2/tor-proxy-needs-the-tor-client.md).
