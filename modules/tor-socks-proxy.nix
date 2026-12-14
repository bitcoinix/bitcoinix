# Reserve Tor's SOCKS TCP port from boot even while Tor is stopped or
# restarting. Otherwise any local user in the host network namespace (also with
# netns-isolation, because Tor runs in the host namespace on nb-br) can bind the
# port, prevent Tor from restarting and intercept or divert SOCKS connections
# from Tor-proxied services.
#
# systemd holds `services.tor.client.socksListenAddress` with a socket unit and
# `tor-socks-proxy` relays each connection to Tor's Unix socket in a 0700
# tor-owned directory.
#
# The build fails when `PrivateNetwork`, `NetworkNamespacePath`,
# `BindNetworkInterface` or `BindToDevice` may give tor.service or the socket
# unit a network of its own, or when `BindNetworkInterface` is set on the
# socket's slice or a parent slice. The socket would open the port in the host
# namespace, and systemd doesn't order a socket unit after the namespace that
# it joins. Set `unix = null` instead, and Tor binds the port in its namespace
# itself. The build also fails when `SocketBindDeny` or a `BPFProgram` hook
# that runs when a socket is created, configured or bound is set on one of
# these slices, because it can block the socket's own bind and leave the port
# free.
{ config, lib, pkgs, utils, ... }:

with lib;
let
  torCfg = config.services.tor;
  torEnabled = torCfg.enable && torCfg.client.enable;
  nbLib = config.nix-bitcoin.lib;
  socketPath = nbLib.torSocksRelaySocket;
  socksDir = dirOf socketPath;
  # The proxy's own /run hides a secrets dir there (/var/run links to /run)
  inherit (config.nix-bitcoin) secretsDir;
  maskSecrets = !any (dir: secretsDir == dir || hasPrefix "${dir}/" secretsDir) [ "/run" "/var/run" ];
  # systemd splits InaccessiblePaths at whitespace outside quotes and expands % specifiers
  secretsDirMask = replaceStrings [ "%" ] [ "%%" ] (builtins.toJSON secretsDir);

  socks = torCfg.client.socksListenAddress;
  # tor.nix copies a path literal to the store, so only the string counts
  unixPath = if isAttrs socks then socks.unix or null else null;
  useProxy = torEnabled && unixPath == socketPath;

  rawAddr = if (socks.addr or null) != null then socks.addr else "127.0.0.1";
  # tor.nix accepts IPv6 addresses wrapped in brackets (e.g. "[::1]").
  bareAddr = removePrefix "[" (removeSuffix "]" rawAddr);
  listenAddr = if hasInfix ":" bareAddr then "[${bareAddr}]" else bareAddr;
  port = socks.port or null;
  listenAddress = "${listenAddr}:${toString port}";

  # A switch replaces a removed socket unit, but doesn't restart a changed one.
  # So the name changes with the address and with the settings that systemd
  # applies to the socket when it opens it.
  proxy = "tor-socks-proxy";
  socket = "${proxy}-${nbLib.listenerHash listenAddress listenerSettings}";
  sliceCheck = nbLib.listenerSliceCheck (config.systemd.sockets.${socket}.socketConfig.Slice or null);

  # Tor's slice and network filters applied to its own listener
  listenerSettings = nbLib.listenerSettings config.systemd.services.tor.serviceConfig;

  # Below `mkDefault`, so that a `mkDefault` on one of these settings wins, and
  # above the option defaults in tor.nix
  mkRelayDefault = mkOverride 1250;

  # Each connection holds two sockets, a duplicate of each and two pipes. Some
  # more fds go to the listening socket, the event loop and the resolver.
  connectionsMax = 4096;
  fdsPerConnection = 8;
  fdsReserved = 64;
in {
  # Keep the TCP addr/port on `socksListenAddress` so every bitcoinix client
  # keeps its configured SOCKS endpoint, while `unix` tells NixOS's torrc
  # generator to bind Tor itself only to the Unix socket. The defaults live in
  # the option's type, so a definition of the whole value at any priority keeps
  # them. This merges with the type in tor.nix, which widens its bare port to
  # an int, but the assertion below refuses a bare port anyway.
  options.services.tor.client.socksListenAddress = mkOption {
    type = types.oneOf [ types.port (types.submodule {
      config = mkIf torEnabled {
        addr = mkRelayDefault "127.0.0.1";
        port = mkRelayDefault 9050;
        IsolateDestAddr = mkRelayDefault true;
        unix = mkRelayDefault socketPath;
      };
    }) ];
  };

  options.nix-bitcoin.torSocksUnits = mkOption {
    type = types.listOf types.str;
    internal = true;
    readOnly = true;
    default = optional useProxy "${socket}.socket";
    defaultText = "(See source)";
    description = ''
      The socket unit that holds Tor's SOCKS port, if any. Services that connect
      to the port bind to it with `bindsTo` and `after`. They then stop when it
      stops and don't start without it, so they never connect to a free port
      that another local user could take.
    '';
  };

  config = mkMerge [
    (mkIf torEnabled {
      assertions = [{
        assertion = isAttrs socks;
        message = ''
          Write `services.tor.client.socksListenAddress` as an attribute set, a
          bare port as `{ port = 9050; }`. bitcoinix's defaults, `unix` among
          them, apply only to that form.
        '';
      } {
        assertion = unixPath == null || unixPath == socketPath;
        message = ''
          `services.tor.client.socksListenAddress.unix` must be the string
          "${socketPath}", where bitcoinix relays Tor's SOCKS port, or `null` to
          let Tor bind its TCP port directly. With another Unix socket, Tor binds
          no TCP port, and any local user could take the port that clients
          connect to. A path literal breaks the torrc.
        '';
      }];
    })

    (mkIf useProxy {
      assertions = [{
        assertion = !any nbLib.ownNetwork [
          config.systemd.services.tor.serviceConfig
          config.systemd.sockets.${socket}.socketConfig
        ];
        message = ''
          bitcoinix holds Tor's SOCKS port with a socket in the host network
          namespace. So `PrivateNetwork`, `NetworkNamespacePath`,
          `BindNetworkInterface` and `BindToDevice` must not give tor.service
          or ${socket}.socket a network of their own. bitcoinix reads only one
          plain value of each: write `lib.mkForce false` for `PrivateNetwork`,
          or "" for the others. To run Tor in a network of its own, set
          `services.tor.client.socksListenAddress.unix = null;`, so that Tor
          binds the port there itself.
        '';
      } {
        assertion = !(sliceCheck ? invalidSlice);
        message = ''
          bitcoinix checks the slice of ${socket}.socket for
          `BindNetworkInterface` and bind policies, but its `Slice` value
          ${builtins.toJSON (sliceCheck.invalidSlice or null)}
          is not a plain, well-formed slice name. Set one plain slice name
          (like `nb-tor.slice` or `-.slice`), or omit `Slice` to use
          `system.slice`.
        '';
      } {
        assertion = !(sliceCheck ? boundSlice);
        message = ''
          bitcoinix holds Tor's SOCKS port with ${socket}.socket in the host
          network namespace, and `BindNetworkInterface` on
          ${toString (sliceCheck.boundSlice or "")} binds the held socket to one
          interface, which breaks reaching the port on the other interfaces
          (loopback included). bitcoinix reads only a missing setting or one
          plain `""` as unset, and refuses other spellings such as `[ "eth0" "" ]`. Move
          `systemd.services.tor` to another slice, set
          `BindNetworkInterface = ""` on ${toString (sliceCheck.boundSlice or "")},
          or set `services.tor.client.socksListenAddress.unix = null;`.
        '';
      } {
        assertion = !(sliceCheck ? bindPolicySlice);
        message = ''
          systemd creates the socket that holds Tor's SOCKS port in the slice
          of ${socket}.socket, which bitcoinix copies from `systemd.services.tor`.
          A bind policy on that slice or a parent slice can block the socket
          unit's own bind and leave the port unheld for another local user. So
          bitcoinix refuses the bind policy on ${toString (sliceCheck.bindPolicySlice or "")}.
          It refuses each `SocketBindDeny` entry after the last `""`, also one
          for another address family, protocol or port, or one that a
          `SocketBindAllow` entry covers. It also refuses `BPFProgram` hooks
          that run when a socket is created, configured or bound, like `bind4`,
          `post_bind4`, `sock_create` and `setsockopt`. Put the bind policy on
          `systemd.services.tor`, which bitcoinix doesn't copy to the socket
          unit, move `systemd.services.tor` to another slice, or set
          `services.tor.client.socksListenAddress.unix = null;`.
        '';
      } {
        assertion = nbLib.listenerSettingsArePlain config.systemd.services.tor.serviceConfig;
        message = ''
          bitcoinix copies the `Slice` and network filters of
          `systemd.services.tor` line by line to the socket unit that holds Tor's
          SOCKS port, so it refuses spellings that it can't copy unchanged. They
          must not use % specifiers, which would resolve to the socket unit's
          name, backslashes or line breaks. Each `BPFProgram` must be a plain
          `type:path`, like `ingress:/sys/fs/bpf/filter`.
        '';
      } {
        assertion = isInt port && port > 0;
        message = ''
          `services.tor.client.socksListenAddress.port` must be a fixed non-zero
          TCP port when bitcoinix holds Tor's SOCKS port with a systemd socket.
          Omit this setting to use port 9050, or set
          `services.tor.client.socksListenAddress.unix = null;` to let Tor bind
          its TCP port directly.
        '';
      }];

      system.checks = [
        # Tor sees every client as the relay, so a SocksPolicy can't filter them.
        # Check the torrc that tor.service reads for one, and for `%include`.
        # Tor must also listen on the relay's socket and must not bind the TCP
        # port that systemd holds, for example with a forced `SOCKSPort`, and it
        # refuses a value for SocksPortLines. This also covers the lines that a
        # newline in a setting adds.
        (pkgs.runCommand "check-tor-socks-torrc" {
          # Keep the string context, so the check depends on the torrc
          execStart = config.systemd.services.tor.serviceConfig.ExecStart;
          relaySocket = socketPath;
          socksAddress = bareAddr;
          socksPort = toString port;
        } ''
          ${pkgs.buildPackages.python3}/bin/python3 -I ${./tor-socks-proxy/check-torrc.py}
          touch $out
        '')
        # systemd skips addresses it can't parse. A path or @name creates a Unix
        # socket instead. Either would leave the SOCKS port unreserved. The
        # socket is IPv6-only, so systemd can't bind an IPv4-mapped address.
        (pkgs.runCommand "check-tor-socks-address" { address = bareAddr; } ''
          ${pkgs.buildPackages.python3}/bin/python3 -I -c '
          import ipaddress, os, sys
          address = os.environ["address"]
          try:
              ip = ipaddress.ip_address(address)
              valid = "%" not in address
          except ValueError:
              valid = False
          if not valid:
              sys.exit("Error: services.tor.client.socksListenAddress.addr must be a numeric "
                       f"IP address without a zone ID, like 127.0.0.1 or [::1], not {address!r}")
          mapped = getattr(ip, "ipv4_mapped", None)
          if mapped is not None:
              sys.exit("Error: services.tor.client.socksListenAddress.addr must not be an "
                       f"IPv4-mapped IPv6 address, use {mapped} instead of [{address}]")
          '
          touch $out
        '')
      ];

      # Create the 0700 directory for Tor's Unix socket from boot so it survives
      # tor.service restarts (keeping tor-socks-proxy's bind mount intact), and
      # ensure /var/lib/tor exists before tor-socks-proxy masks it fail-closed.
      systemd.tmpfiles.rules = [
        "d /var/lib/tor 0700 tor tor -"
        "d ${socksDir} 0700 tor tor -"
      ];

      # Tor runs in its own RootDirectory, so bind-mount the dir in.
      systemd.services.tor.serviceConfig.BindPaths = [ socksDir ];

      systemd.sockets.${socket} = {
        wantedBy = [ "sockets.target" ];
        after = nbLib.listenerUnitAfter listenerSettings;
        listenStreams = [ listenAddress ];
        socketConfig = listenerSettings // {
          Service = "${proxy}.service";
          # Listen before the chosen address exists, e.g. nb-br or WireGuard.
          FreeBind = true;
          BindIPv6Only = "ipv6-only";
          # Hitting the trigger limit would close the listening socket.
          TriggerLimitIntervalSec = 0;
        };
      };

      systemd.services.${proxy} = {
        requires = [ "${socket}.socket" ];
        # Start after setup-secrets when both start together
        after = [ "${socket}.socket" "nix-bitcoin-secrets.target" ];
        # Keep the proxy running until daemon-reload so an incoming connection
        # during a switch can't start the previous unit again.
        stopIfChanged = false;
        # A service hitting its start limit would close the listening socket.
        startLimitIntervalSec = 0;
        serviceConfig = nbLib.defaultHardening // {
          ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd"
            + " --connections-max=${toString connectionsMax} ${socketPath}";
          User = "tor";
          Group = "tor";
          # Expose only /run/tor-socks under a read-only /run of its own, hiding
          # local resolvers as well as /run/tor (control socket and
          # ClientOnionAuthDir) across Tor restarts. systemd keeps one mount per
          # path, and the host's read-only /run from `defaultHardening` would
          # replace this one.
          ReadOnlyPaths = [ "/dev" ];
          TemporaryFileSystem = "/run:ro,mode=0755";
          BindReadOnlyPaths = [ socksDir ];
          # Mask Tor's state dir (onion private keys) and bitcoinix secrets. A
          # connection can start the proxy before setup-secrets creates the
          # secrets dir, and a mask with `-` would then be skipped as long as the
          # proxy runs. So the proxy creates the dir first, like setup-secrets,
          # and both masks fail closed.
          ExecStartPre = optional maskSecrets
            "+${pkgs.coreutils}/bin/mkdir -p -m 0700 ${utils.escapeSystemdExecArg secretsDir}";
          InaccessiblePaths = [ "/var/lib/tor" ] ++ optional maskSecrets secretsDirMask;
          PrivateNetwork = true;
          RestrictAddressFamilies = "AF_UNIX";
          SystemCallFilter = nbLib.defaultHardening.SystemCallFilter ++ [ "name_to_handle_at" ];
          Restart = "always";
          RestartSec = "1s";
          RestartSteps = 5;
          RestartMaxDelaySec = "1min";
          LimitNOFILE = connectionsMax * fdsPerConnection + fdsReserved;
        };
      };
    })
  ];
}
