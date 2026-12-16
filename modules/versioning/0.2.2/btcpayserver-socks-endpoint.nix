{ config, ... }:

{
  # The predicate that selects BTCPay Server's `socksendpoint` in btcpayserver.nix
  condition = config.services.btcpayserver.enable && !config.nix-bitcoin.lib.torClientEnabled;
  message = ''
    The Tor client (`services.tor.enable` and `services.tor.client.enable`) is disabled,
    so BTCPay Server's `socksendpoint` is now the closed port 127.0.0.1:1 instead of
    `services.tor.client.socksListenAddress`. Nothing changes if no SOCKS proxy listened
    at that address. If a Tor SOCKS proxy outside `services.tor` listened there, BTCPay
    Server no longer uses it, and its connections to onion addresses fail: payouts to
    onion Lightning Addresses or LNURLs, a Lightning node at an onion address and onion
    Payjoin endpoints. To keep them, enable the Tor client with
    `services.tor = { enable = true; client.enable = true; };`.
  '';
}
