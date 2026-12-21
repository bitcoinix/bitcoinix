# Reserve i2pd's SAM TCP port from boot even while i2pd is stopped or
# restarting. Otherwise any local user in the host network namespace (also
# with netns-isolation, because i2pd runs in the host namespace on nb-br) can
# bind the SAM port and intercept bitcoind's I2P traffic.
#
# i2pd's SAM bridge doesn't support Unix sockets, so bitcoinix patches i2pd to
# adopt the listening socket passed by systemd via LISTEN_FDS. i2pd still binds
# the SAM UDP port itself, which bitcoind doesn't use: systemd sets SO_REUSEADDR
# on its sockets, which would let any user share a UDP port.
#
# The build fails when `PrivateNetwork`, `NetworkNamespacePath`,
# `BindNetworkInterface` or `BindToDevice` may give i2pd.service or the socket
# unit a network of its own, or when `BindNetworkInterface` is set on the
# socket's slice or a parent slice. The socket would open the port in the host
# namespace, and systemd doesn't order a socket unit after the namespace that
# it joins. Run i2pd with SAM in the host namespace, or disable SAM. The build
# also fails when `SocketBindDeny` or a `BPFProgram` hook that runs when a
# socket is created, configured or bound is set on one of these slices,
# because it can block the socket's own bind and leave the port free.
{ config, lib, pkgs, ... }:

with lib;
let
  cfg = config.services.i2pd;
  # `lib.mkForce null` leaves i2pd's defaults
  sam = let settings = cfg.settings.sam or {}; in if isAttrs settings then settings else {};
  # i2pd also enables SAM for values like "true", 1 or null, and without the
  # setting (its default). So take anything but `false` as enabled here, and
  # allow only a bool below.
  enabled = cfg.enable && (sam.enabled or null) != false;

  # bitcoind and netns-isolation read these settings too, so the assertions
  # below refuse null. i2pd needs the address without brackets, so the check
  # below rejects them.
  address = sam.address or "127.0.0.1";
  port = sam.port or 7656;
  # Null and `{ _secret = ...; }` fail the assertions below, not evaluation here.
  listenAddress = optionalString (isString address && isInt port)
    "${if hasInfix ":" address then "[${address}]" else address}:${toString port}";

  # A switch replaces a removed socket unit, but doesn't restart a changed one.
  # So the name changes with the address and with the settings that systemd
  # applies to the socket when it opens it.
  socket = "i2pd-sam-${nbLib.listenerHash listenAddress listenerSettings}";
  sliceCheck = nbLib.listenerSliceCheck (config.systemd.sockets.${socket}.socketConfig.Slice or null);
  patch = "sam-socket-activation.patch";
  nbLib = config.nix-bitcoin.lib;
  # i2pd's slice and network filters applied to its own listener
  listenerSettings = nbLib.listenerSettings config.systemd.services.i2pd.serviceConfig;
in {
  options.nix-bitcoin.i2pdSamUnits = mkOption {
    type = types.listOf types.str;
    internal = true;
    readOnly = true;
    default = optional enabled "${socket}.socket";
    defaultText = "(See source)";
    description = ''
      The socket unit that holds i2pd's SAM port, if any. Services that connect
      to the port bind to it with `bindsTo` and `after`. They then stop when it
      stops and don't start without it, so they never connect to a free port
      that another local user could take.
    '';
  };

  config = mkIf enabled {
    assertions = [{
      assertion = !any nbLib.ownNetwork [
        config.systemd.services.i2pd.serviceConfig
        config.systemd.sockets.${socket}.socketConfig
      ];
      message = ''
        bitcoinix holds i2pd's SAM port with a socket in the host network
        namespace. So `PrivateNetwork`, `NetworkNamespacePath`,
        `BindNetworkInterface` and `BindToDevice` must not give i2pd.service
        or ${socket}.socket a network of their own. bitcoinix reads only one
        plain value of each: write `lib.mkForce false` for `PrivateNetwork`,
        or "" for the others. To run i2pd in a network of its own, set
        `services.i2pd.settings.sam.enabled = false;`.
      '';
    } {
      assertion = !(sliceCheck ? invalidSlice);
      message = ''
        bitcoinix checks the slice of ${socket}.socket for
        `BindNetworkInterface` and bind policies, but its `Slice` value
        ${builtins.toJSON (sliceCheck.invalidSlice or null)}
        is not a plain, well-formed slice name. Set one plain slice name
        (like `nb-i2p.slice` or `-.slice`), or omit `Slice` to use
        `system.slice`.
      '';
    } {
      assertion = !(sliceCheck ? boundSlice);
      message = ''
        bitcoinix holds i2pd's SAM port with ${socket}.socket in the host
        network namespace, and `BindNetworkInterface` on
        ${toString (sliceCheck.boundSlice or "")} binds the held socket to one
        interface, which breaks reaching the port on the other interfaces
        (loopback included). bitcoinix reads only a missing setting or one plain
        `""` as unset, and refuses other spellings such as `[ "eth0" "" ]`. Move
        `systemd.services.i2pd` to another slice, set
        `BindNetworkInterface = ""` on ${toString (sliceCheck.boundSlice or "")},
        or set `services.i2pd.settings.sam.enabled = false;`.
      '';
    } {
      assertion = !(sliceCheck ? bindPolicySlice);
      message = ''
        systemd creates the socket that holds i2pd's SAM port in the slice of
        ${socket}.socket, which bitcoinix copies from `systemd.services.i2pd`.
        A bind policy on that slice or a parent slice can block the socket
        unit's own bind and leave the port unheld for another local user. So
        bitcoinix refuses the bind policy on ${toString (sliceCheck.bindPolicySlice or "")}.
        It refuses each `SocketBindDeny` entry after the last `""`, also one
        for another address family, protocol or port, or one that a
        `SocketBindAllow` entry covers. It also refuses `BPFProgram` hooks that
        run when a socket is created, configured or bound, like `bind4`,
        `post_bind4`, `sock_create` and `setsockopt`. Put the bind policy on
        `systemd.services.i2pd`, which bitcoinix doesn't copy to the socket
        unit, move `systemd.services.i2pd` to another slice, or set
        `services.i2pd.settings.sam.enabled = false;`.
      '';
    } {
      assertion = nbLib.listenerSettingsArePlain config.systemd.services.i2pd.serviceConfig;
      message = ''
        bitcoinix copies the `Slice` and network filters of
        `systemd.services.i2pd` line by line to the socket unit that holds the
        SAM port, so it refuses spellings that it can't copy unchanged. They
        must not use % specifiers, which would resolve to the socket unit's
        name, backslashes or line breaks. Each `BPFProgram` must be a plain
        `type:path`, like `ingress:/sys/fs/bpf/filter`.
      '';
    } {
      assertion = isBool (sam.enabled or null);
      message = ''
        `services.i2pd.settings.sam.enabled` must be `true` or `false`.
        bitcoinix holds the SAM port with a systemd socket only when it's `true`.
        i2pd enables SAM when the setting is missing.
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
      after = nbLib.listenerUnitAfter listenerSettings;
      listenStreams = [ listenAddress ];
      socketConfig = listenerSettings // {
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
