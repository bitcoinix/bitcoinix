# Reserve a dashboard's HTTP port even when it is stopped. Otherwise another
# local user could serve a login page there and collect the operator's password.
# With netns-isolation only root can enter the dashboard's network namespace,
# so the dashboard listens on TCP itself.
# `connectionsMax` raises the proxy's default limit of 256 connections.
{ name, socketPath, user, connectionsMax ? null }:
{ config, lib, ... }:

with lib;
let
  # Each connection holds two sockets, a duplicate of each and two pipes. Some
  # more fds go to the listening socket, the event loop and the resolver.
  fdsPerConnection = 8;
  fdsReserved = 64;
  cfg = config.services.${name};
  dataDir = cfg.dataDir or null;
  nbLib = config.nix-bitcoin.lib;
  # The dashboard's module gives `address` the type `nbLib.types.ipAddress`
  # and `port` the type `nbLib.types.nonZeroPort`.
  # systemd skips addresses it can't parse. A path or @name creates a Unix
  # socket instead. Either would leave the HTTP port unreserved.
  listenAddress = nbLib.bindAddressWithPort cfg.address cfg.port;
  # The dashboard's slice and network filters applied to its own listener.
  listenerSettings = nbLib.listenerSettings config.systemd.services.${name}.serviceConfig;
  # A switch replaces a removed socket unit, but doesn't restart a changed one.
  # So the name changes with the address and with the settings that systemd
  # applies to the socket when it opens it.
  proxy = "${name}-proxy";
  socket = "${proxy}-${nbLib.listenerHash listenAddress listenerSettings}";
  sliceCheck = nbLib.listenerSliceCheck (config.systemd.sockets.${socket}.socketConfig.Slice or null);
in {
  config = mkIf (cfg.enable && !config.nix-bitcoin.netns-isolation.enable) {
    assertions = [{
      assertion = !any nbLib.ownNetwork [
        config.systemd.services.${name}.serviceConfig
        config.systemd.sockets.${socket}.socketConfig
      ];
      message = ''
        bitcoinix holds ${name}'s port with a socket in the host network
        namespace. So `PrivateNetwork` and `NetworkNamespacePath` must not give
        `systemd.services.${name}` or ${socket}.socket a network namespace of
        their own, and `BindNetworkInterface` and `BindToDevice` must not bind
        their sockets to one interface, which breaks reaching the port on the
        other interfaces (loopback included). bitcoinix reads only one plain
        value of each: write `lib.mkForce false` for `PrivateNetwork`, or ""
        for the others. To run ${name} in a network namespace of its own,
        enable `nix-bitcoin.netns-isolation`.
      '';
    } {
      assertion = !(sliceCheck ? invalidSlice);
      message = ''
        bitcoinix checks the slice of ${socket}.socket for
        `BindNetworkInterface` and bind policies, but its `Slice` value
        ${builtins.toJSON (sliceCheck.invalidSlice or null)}
        is not a plain, well-formed slice name. Set one plain slice name
        (like `nb-dash.slice` or `-.slice`), or omit `Slice` to use
        `system.slice`.
      '';
    } {
      assertion = !(sliceCheck ? boundSlice);
      message = ''
        bitcoinix holds ${name}'s port with ${socket}.socket in the host network
        namespace, and `BindNetworkInterface` on
        ${toString (sliceCheck.boundSlice or "")} binds the held socket to one
        interface, which breaks reaching the port on the other interfaces
        (loopback included). bitcoinix reads only a missing setting or one plain
        `""` as unset, and refuses other spellings such as `[ "eth0" "" ]`. Move
        `systemd.services.${name}` to another slice, set
        `BindNetworkInterface = ""` on ${toString (sliceCheck.boundSlice or "")},
        or enable `nix-bitcoin.netns-isolation`.
      '';
    } {
      assertion = !(sliceCheck ? bindPolicySlice);
      message = ''
        systemd creates the socket that holds ${name}'s port in the slice of
        ${socket}.socket, which bitcoinix copies from `systemd.services.${name}`.
        A bind policy on that slice or a parent slice can block the socket
        unit's own bind and leave the port unheld for another local user. So
        bitcoinix refuses the bind policy on ${toString (sliceCheck.bindPolicySlice or "")}.
        It refuses each `SocketBindDeny` entry after the last `""`, also one
        for another address family, protocol or port, or one that a
        `SocketBindAllow` entry covers. It also refuses `BPFProgram` hooks that
        run when a socket is created, configured or bound, like `bind4`,
        `post_bind4`, `sock_create` and `setsockopt`. Put the bind policy on
        `systemd.services.${name}`, which bitcoinix doesn't copy to the socket
        unit, move `systemd.services.${name}` to another slice, or enable
        `nix-bitcoin.netns-isolation`.
      '';
    } {
      assertion = nbLib.listenerSettingsArePlain config.systemd.services.${name}.serviceConfig;
      message = ''
        bitcoinix copies the `Slice` and network filters of
        `systemd.services.${name}` line by line to the socket unit that holds
        its port, so it refuses spellings that it can't copy unchanged. They
        must not use % specifiers, which systemd would resolve for the socket
        unit rather than the service, backslashes or line breaks. Each
        `BPFProgram` must be a plain `type:path`, like
        `ingress:/sys/fs/bpf/filter`.
      '';
    }];

    systemd.sockets.${socket} = {
      wantedBy = [ "sockets.target" ];
      after = nbLib.listenerUnitAfter listenerSettings;
      listenStreams = [ listenAddress ];
      socketConfig = listenerSettings // {
        Service = "${proxy}.service";
        # Listen before the chosen address exists, e.g. a WireGuard address.
        FreeBind = true;
        # Match Node's dual-stack listener, regardless of net.ipv6.bindv6only.
        BindIPv6Only = "both";
      };
    };

    systemd.services.${proxy} = {
      requires = [ "${socket}.socket" ];
      # The proxy masks the secrets directory, which must already exist.
      after = [ "${socket}.socket" "nix-bitcoin-secrets.target" ];
      # Keep the proxy running until daemon-reload so an incoming connection
      # during a switch can't start the previous unit again.
      stopIfChanged = false;
      # A service hitting its start limit would close the listening socket.
      startLimitIntervalSec = 0;
      serviceConfig = nbLib.defaultHardening // {
        ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd"
          + optionalString (connectionsMax != null) " --connections-max=${toString connectionsMax}"
          + " ${socketPath}";
        # The dashboard grants this user access to its Unix socket.
        User = user;
        # Fail closed if a mask is missing. The socket stays held while the
        # proxy retries. It needs neither the database nor local resolvers.
        # An empty InaccessiblePaths= resets all preceding masks in systemd.
        InaccessiblePaths = nbLib.localResolverPaths ++ optional (dataDir != null && dataDir != "") dataDir
          ++ [ config.nix-bitcoin.secretsDir ];
        PrivateNetwork = true;
        RestrictAddressFamilies = "AF_UNIX";
        SystemCallFilter = nbLib.defaultHardening.SystemCallFilter ++ [ "name_to_handle_at" ];
        Restart = "always";
        RestartSec = "1s";
        RestartSteps = 5;
        RestartMaxDelaySec = "1min";
      } // optionalAttrs (connectionsMax != null) {
        LimitNOFILE = connectionsMax * fdsPerConnection + fdsReserved;
      };
    };
  };
}
