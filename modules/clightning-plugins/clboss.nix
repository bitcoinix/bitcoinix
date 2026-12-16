{ config, lib, pkgs, ... }:

with lib;
let
  cfg = config.services.clightning.plugins.clboss;
  cln = config.services.clightning;
  network = config.services.bitcoind.network;
in
{
  options.services.clightning.plugins.clboss = {
    enable = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Whether to enable CLBOSS (Core Lightning plugin).
        See also: https://github.com/ksedgwic/clboss#operating
      '';
    };
    min-onchain = mkOption {
      type = types.ints.positive;
      default = 30000;
      description = ''
        Target amount (in satoshi) that CLBOSS will leave on-chain.
        clboss will only open new channels if the funds in your Core Lightning wallet are
        larger than this amount.
      '';
    };
    min-channel = mkOption {
      type = types.ints.positive;
      default = 500000;
      description = "The minimum size (in satoshi) of channels created by CLBOSS.";
    };
    max-channel = mkOption {
      type = types.ints.positive;
      default = 16777215;
      description = "The maximum size (in satoshi) of channels created by CLBOSS.";
    };
    zerobasefee = mkOption {
      type = types.enum [ "require" "allow" "disallow" ];
      default = "allow";
      description = ''
        `require`: set `base_fee` to 0.
        `allow`: set `base_fee` according to the CLBOSS heuristics, which may include value 0.
        `disallow`: set `base_fee` to according to the CLBOSS heuristics, with a minimum value of 1.
      '';
    };
    package = mkOption {
      type = types.package;
      default = config.nix-bitcoin.pkgs.clboss;
      defaultText = "config.nix-bitcoin.pkgs.clboss";
      description = "The package providing clboss binaries.";
    };
    torify = mkOption {
      internal = true;
      readOnly = true;
      # Like Core Lightning, CLBOSS uses `services.clightning.proxy`
      default = if cln.proxy != null
        then config.nix-bitcoin.lib.mkTorify cln.proxy
        else config.nix-bitcoin.torify;
      defaultText = "(See source)";
      description = "The torify wrapper that CLBOSS uses with `services.clightning.tor.proxy`.";
    };
  };

  config = mkIf cfg.enable {
    # TODO-EXTERNAL: CLBOSS recognizes chain names in Boss/Mod/Initiator.cpp.
    assertions = [{
      assertion = !cln.enable || elem network [ "mainnet" "regtest" "signet" ];
      message = "services.clightning.plugins.clboss does not support ${network}.";
    }];

    services.clightning.pluginsConfig = ''
      plugin=${cfg.package}/bin/clboss
      clboss-min-onchain=${toString cfg.min-onchain}
      clboss-min-channel=${toString cfg.min-channel}
      clboss-max-channel=${toString cfg.max-channel}
      clboss-zerobasefee=${cfg.zerobasefee}
    '';

    systemd.services.clightning = let
      # Core Lightning binds to the socket for its own proxy. Without one,
      # torify still connects to Tor's SOCKS port. Without the units, this
      # doesn't read `cln.proxy`, whose default throws while Tor doesn't listen
      # on its SOCKS port.
      units = config.nix-bitcoin.torSocksUnits;
      torSocksUnits = optionals (cln.tor.proxy && units != [] && cln.proxy == null) units;
    in {
      path = [
        pkgs.dnsutils
      ] ++ optional cln.tor.proxy (hiPrio cfg.torify);
      bindsTo = torSocksUnits;
      after = torSocksUnits;
    };
  };
}
