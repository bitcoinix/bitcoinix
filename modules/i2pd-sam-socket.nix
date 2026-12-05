# Reserve i2pd's SAM TCP port from boot even while i2pd is stopped or
# restarting. Otherwise any local user in the host network namespace (also
# with netns-isolation, because i2pd runs in the host namespace on nb-br) can
# bind the SAM port and intercept bitcoind's I2P traffic.
#
# i2pd's SAM bridge doesn't support Unix sockets, so bitcoinix patches i2pd to
# adopt the listening socket passed by systemd via LISTEN_FDS. i2pd still binds
# the SAM UDP port itself, which bitcoind doesn't use: systemd sets SO_REUSEADDR
# on its sockets, which would let any user share a UDP port.
{ config, lib, pkgs, ... }:

with lib;
let
  cfg = config.services.i2pd;
  sam = cfg.settings.sam or {};
  # i2pd also enables SAM for values like "true", 1 or null (its default). So
  # take any value but `false` as enabled here, and allow only a bool below.
  enabled = cfg.enable && (sam.enabled or false) != false;

  # bitcoind and netns-isolation read these settings too, so the assertions
  # below refuse null. i2pd needs the address without brackets, so the check
  # below rejects them.
  address = sam.address or "127.0.0.1";
  port = sam.port or 7656;
  # Null and `{ _secret = ...; }` fail the assertions below, not evaluation here.
  listenAddress = optionalString (isString address && isInt port)
    "${if hasInfix ":" address then "[${address}]" else address}:${toString port}";

  # A switch replaces a removed socket unit, but doesn't restart a changed one.
  socket = "i2pd-sam-${substring 0 8 (builtins.hashString "sha256" listenAddress)}";
  patch = "sam-socket-activation.patch";
  # i2pd's IP filters applied to its own listener. Apply them to the socket
  # that holds the port now.
  ipFilters = filterAttrs (key: _: elem key [ "IPAddressAllow" "IPAddressDeny" ])
    config.systemd.services.i2pd.serviceConfig;
in {
  config = mkIf enabled {
    assertions = [{
      assertion = isBool sam.enabled;
      message = ''
        `services.i2pd.settings.sam.enabled` must be `true` or `false`.
        bitcoinix holds the SAM port with a systemd socket only when it's `true`.
      '';
    } {
      assertion = isString address;
      message = ''
        `services.i2pd.settings.sam.address` must be an IP address, like
        127.0.0.1 or ::1, not null or a secret. The systemd socket needs it when
        the system is built. Omit this setting to use 127.0.0.1.
      '';
    } {
      assertion = isInt port && port > 0 && port < 65536;
      message = ''
        `services.i2pd.settings.sam.port` must be a TCP port from 1 to 65535.
        The systemd socket needs a fixed port. Omit this setting to use port 7656.
      '';
    }];

    # systemd skips addresses it can't parse. A path or @name creates a Unix
    # socket instead. Either would leave the SAM port unreserved.
    system.checks = [
      (pkgs.runCommand "check-i2pd-sam-address" { inherit address; } ''
        ${pkgs.buildPackages.python3}/bin/python3 -I -c '
        import ipaddress, os, sys
        address = os.environ["address"]
        try:
            ipaddress.ip_address(address)
            valid = "%" not in address
        except ValueError:
            valid = False
        if not valid:
            sys.exit("Error: services.i2pd.settings.sam.address must be a numeric IP address "
                     f"without a zone ID, like 127.0.0.1 or ::1, not {address!r}")
        '
        touch $out
      '')
    ];

    services.i2pd.package = mkDefault config.nix-bitcoin.pkgs.i2pd;
    warnings = optional (!any (p: hasSuffix patch (toString p)) (cfg.package.patches or [])) ''
      `services.i2pd.package` lacks pkgs/i2pd/${patch}, so i2pd can't adopt
      the SAM socket that systemd holds and runs without SAM.
    '';

    systemd.sockets.${socket} = {
      wantedBy = [ "sockets.target" ];
      listenStreams = [ listenAddress ];
      socketConfig = ipFilters // {
        Service = "i2pd.service";
        # Listen before the chosen address exists, e.g. nb-br.
        FreeBind = true;
        # i2pd's own listener doesn't set IPV6_V6ONLY, so it follows the
        # net.ipv6.bindv6only sysctl. Do the same. The kernel reads the sysctl
        # when systemd creates the socket at boot, so a change applies after a
        # reboot.
        BindIPv6Only = "default";
        # Hitting the trigger limit would close the listening socket.
        TriggerLimitIntervalSec = 0;
      };
    };

    systemd.services.i2pd = {
      requires = [ "${socket}.socket" ];
      after = [ "${socket}.socket" ];
      # Restart i2pd after daemon-reload, so a connection during a switch
      # can't start the previous unit again.
      stopIfChanged = false;
      # Hitting the start limit would close the listening socket.
      startLimitIntervalSec = 0;
    };
  };
}
