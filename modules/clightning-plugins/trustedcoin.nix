{ config, lib, ... }:

with lib;
let
  cfg = config.services.clightning.plugins.trustedcoin;
  network = config.services.bitcoind.network;
in
{
  options.services.clightning.plugins.trustedcoin = {
    enable = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Whether to enable Trustedcoin (Core Lightning plugin).
        Warning: With {option}`tor.proxy` disabled, trustedcoin fetches block data
        over clearnet, so option {option}`services.clightning.tor.enforce` is
        automatically disabled for the whole clightning service.
      '';
    };

    package = mkOption {
      type = types.package;
      default = config.nix-bitcoin.pkgs.trustedcoin;
      defaultText = "config.nix-bitcoin.pkgs.trustedcoin";
      description = "The package providing trustedcoin binaries.";
    };

    tor.proxy = mkOption {
      type = types.bool;
      default = config.services.clightning.tor.proxy;
      description = ''
        Whether to proxy outgoing connections with Tor.
        Warning: When disabled, option {option}`services.clightning.tor.enforce` is
        automatically disabled for the whole clightning service, because
        trustedcoin needs clearnet HTTPS connections to its block explorers.
      '';
    };
  };

  config = mkIf cfg.enable {
    # TODO-EXTERNAL: Trustedcoin maps chain names and block explorers in main.go.
    assertions = [{
      assertion = !config.services.clightning.enable || elem network [ "mainnet" "regtest" "signet" ];
      message = "services.clightning.plugins.trustedcoin does not support ${network}.";
    }];

    services.clightning = {
      useBcliPlugin = false;
      pluginsConfig = ''
        plugin=${cfg.package}/bin/trustedcoin
      '';
      # Without the proxy, trustedcoin needs clearnet access. This drops
      # enforcement for the whole clightning unit, see the option descriptions.
      tor.enforce = mkIf (!cfg.tor.proxy) false;
    };

    systemd.services.clightning = mkIf cfg.tor.proxy (let
      clnProxy = config.services.clightning.proxy;
      proxy = if clnProxy != null then clnProxy else config.nix-bitcoin.torClientAddressWithPort;
      # trustedcoin uses the Tor SOCKS port also when clightning doesn't.
      # Connect to it only while systemd holds it.
      torSocksUnits = config.nix-bitcoin.lib.torSocksUnitsFor proxy;
    in {
      bindsTo = torSocksUnits;
      after = torSocksUnits;
      environment.HTTPS_PROXY = "socks5://${proxy}";
    });
  };
}
