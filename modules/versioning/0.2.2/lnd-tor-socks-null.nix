{ config, ... }:

let
  inherit (config.services) lnd;
  # The default of `tor-socks` throws without the Tor client
  socks = builtins.tryEval lnd.tor-socks;
in {
  condition = lnd.enable && lnd.tor.proxy && socks.success && socks.value == null;
  message = ''
    lnd with `services.lnd.tor.proxy` and `services.lnd.tor-socks = null;` used lnd's
    default SOCKS proxy localhost:9050, also when Tor's SOCKS port was elsewhere.
    This now fails evaluation. Remove the `null` setting to use Tor's SOCKS port, or
    set `services.lnd.tor-socks` to the proxy explicitly, such as "127.0.0.1:9050".
  '';
}
