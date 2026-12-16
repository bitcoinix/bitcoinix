{ config, lib, ... }:

let
  inherit (config.services) clightning;
  nbLib = config.nix-bitcoin.lib;
  endpoint = addr: port: "${nbLib.ipAddressBits addr}:${toString port}";
  # Before 0.2.2, CLBOSS's torify wrapper connected to Tor's SOCKS port at
  # `torClient`, whatever `services.clightning.proxy` was. It required IPv4,
  # so a config with another Tor address didn't build then. Now it connects to
  # the IPv4 address and port in `services.clightning.proxy`.
  changed = builtins.tryEval (clightning.proxy != null && (let
    parts = builtins.match "([0-9.]+):([0-9]+)" clightning.proxy;
    tor = nbLib.torClient;
  in nbLib.isIPv4 tor.addr && parts != null && nbLib.isIPv4 (lib.head parts)
    && endpoint (lib.head parts) (lib.last parts) != endpoint tor.addr tor.port));
in {
  condition = clightning.enable && clightning.plugins.clboss.enable && clightning.tor.proxy
    && changed.success && changed.value;
  message = ''
    CLBOSS's torify wrapper now connects through `services.clightning.proxy`
    (${toString clightning.proxy}), like Core Lightning and trustedcoin, instead of
    Tor's SOCKS port `services.tor.client.socksListenAddress`. Check that this proxy
    accepts CLBOSS's connections.
  '';
}
