{ config, options, lib, ... }:

with lib;
let
  inherit (config) services;
  # Only inspect settings of enabled services. Force the selected values inside
  # tryEval, including list elements: their new types may reject them on merge.
  # This honors mkForce/mkIf and submodule merges without forcing whole services.
  serviceFields = {
    bitcoind = [ "address" "port" "onionPort" "whitelistedPort" "rpc.address"
      "rpc.port" "rpc.allowip" "rest.localSources" "addnodes" "proxy" ];
    btcpayserver = [ "address" "port" ];
    nbxplorer = [ "address" "port" ];
    cdk-mintd = [ "address" "port" ];
    clightning = [ "address" "port" "proxy" ];
    electrs = [ "address" "port" "monitoringPort" ];
    fulcrum = [ "address" "port" ];
    lnd = [ "address" "port" "rpcAddress" "rpcPort" "restAddress" "restPort"
      "tor-socks" "certificate.extraIPs" ];
    mempool = [ "address" "port" ];
    orchard = [ "address" "port" "mintRpcPort" ];
    rtl = [ "address" "port" ];
    unbeholden-lnurl = [ "address" "port" "settings.trusted_proxies" "settings.outbound_proxy" ];
    unbeholden-wallet = [ "address" "port" "allowedHosts" "allowedClients" ];
  };
  paths = concatLists (mapAttrsToList (name: fields:
    optionals services.${name}.enable (map (field: "services.${name}.${field}") fields)
  ) serviceFields)
    ++ optionals (services.clightning.enable && services.clightning.plugins.clnrest.enable)
      [ "services.clightning.plugins.clnrest.address" "services.clightning.plugins.clnrest.port" ]
    ++ optionals (services.clightning.enable && services.clightning.replication.enable
      && services.clightning.replication.sshfs.destination != null)
      [ "services.clightning.replication.sshfs.port" ]
    ++ optionals (services.clightning.enable && services.clightning.plugins.clboss.enable
      && services.clightning.tor.proxy) [ "services.clightning.plugins.clboss.torify" ]
    ++ optionals (services.mempool.enable && services.mempool.frontend.enable)
      [ "services.mempool.frontend.address" "services.mempool.frontend.port" ]
    ++ optional (services.mempool.enable && services.mempool.tor.proxy)
      "services.mempool.settings.SOCKS5PROXY"
    ++ optional (options.nix-bitcoin ? wireguard) "nix-bitcoin.wireguard.subnet";
  values = map (path: {
    name = path;
    value = if path == "services.clightning.plugins.clboss.torify"
      then services.clightning.plugins.clboss.torify.drvPath
      else getAttrFromPath (splitString "." path) config;
  }) paths
    ++ mapAttrsToList (name: client: {
      name = "services.unbeholden-lnurl.settings.payments.clients.${name}.allowed_ips";
      value = client.allowed_ips;
    }) (if services.unbeholden-lnurl.enable then services.unbeholden-lnurl.settings.payments.clients else {})
    ++ mapAttrsToList (name: onion: {
      name = "nix-bitcoin.onionServices.${name}.externalPort";
      value = onion.externalPort;
    }) (filterAttrs (name: onion: onion.enable && services.${name}.enable) config.nix-bitcoin.onionServices);
  valid = entry: let
    result = builtins.tryEval (builtins.deepSeq entry.value (
      # `host` also serves remote-node clients, but Core's local bind/rpcbind
      # parsers do not resolve names. Match the module's listener assertions.
      if entry.name == "services.bitcoind.rpc.address"
        || entry.name == "services.bitcoind.address" && (services.bitcoind.listen || services.bitcoind.listenWhitelisted)
      then config.nix-bitcoin.lib.isIPAddress entry.value
        || config.systemd.services.bitcoind.serviceConfig.Type != "notify"
      else true
    ));
  in result.success && result.value;
  # These settings fail because Tor doesn't listen on its SOCKS port, which
  # that notice reports instead
  torClient = import ./tor-proxy-needs-the-tor-client.nix { inherit config options lib; };
  torClientUsers = optionals torClient.condition torClient.users;
  invalid = map (entry: entry.name) (filter (entry: !elem entry.name torClientUsers && !valid entry) values);
in {
  condition = invalid != [];
  message = ''
    Network option validation now rejects the configured values of:
    ${concatStringsSep ", " invalid}.
    Use numeric listen addresses without zone IDs, one IP address or CIDR per
    allowlist entry, and fixed TCP ports from 1 to 65535. Convert explicit RPC
    netmasks to CIDR notation. Host options take a name or IP without a port;
    proxy endpoints require a numeric IP and port (IPv6 in brackets).
    Bitcoin Core's local peer and RPC listeners require numeric IP addresses;
    host names remain supported with the bitcoind-remote.nix preset.
    LNURL SOCKS URLs may include credentials. I2P addnodes may use port 0.
    CLBOSS with Tor requires an IPv4 SOCKS proxy (services.clightning.proxy)
    for its torify wrapper.
    Replace the rejected values as described in the IP option upgrade notes.
  '';
}
