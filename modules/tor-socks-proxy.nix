# Reserve Tor's SOCKS TCP port from boot even while Tor is stopped or
# restarting. Otherwise any local user in the host network namespace (also with
# netns-isolation, because Tor runs in the host namespace on nb-br) can bind the
# port, prevent Tor from restarting and intercept or divert SOCKS connections
# from Tor-proxied services.
#
# systemd holds `services.tor.client.socksListenAddress` with a socket unit and
# `tor-socks-proxy` relays each connection to Tor's Unix socket in a 0700
# tor-owned directory.
{ config, lib, pkgs, ... }:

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
  proxy = "tor-socks-proxy";
  socket = "${proxy}-${substring 0 8 (builtins.hashString "sha256" listenAddress)}";

  # Tor's IP filters applied to its own listener. Apply them to the socket that
  # holds the port now.
  ipFilters = filterAttrs (key: _: elem key [ "IPAddressAllow" "IPAddressDeny" ])
    config.systemd.services.tor.serviceConfig;

  # Each connection holds two sockets, a duplicate of each and two pipes. Some
  # more fds go to the listening socket, the event loop and the resolver.
  connectionsMax = 4096;
  fdsPerConnection = 8;
  fdsReserved = 64;
in {
  config = mkMerge [
    (mkIf torEnabled {
      # Keep the TCP addr/port on `socksListenAddress` so every bitcoinix client
      # keeps its configured SOCKS endpoint, while `unix` tells NixOS's torrc
      # generator to bind Tor itself only to the Unix socket.
      services.tor.client.socksListenAddress = {
        addr = mkDefault "127.0.0.1";
        port = mkDefault 9050;
        IsolateDestAddr = mkDefault true;
        unix = mkDefault socketPath;
      };

      assertions = [{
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
        # This also covers the lines that a newline in a setting adds.
        (pkgs.runCommand "check-tor-socks-torrc" {
          # Keep the string context, so the check depends on the torrc
          execStart = config.systemd.services.tor.serviceConfig.ExecStart;
        } ''
          ${pkgs.buildPackages.python3}/bin/python3 -I ${./tor-socks-proxy/check-torrc.py}
          touch $out
        '')
        # systemd skips addresses it can't parse. A path or @name creates a Unix
        # socket instead. Either would leave the SOCKS port unreserved.
        (pkgs.runCommand "check-tor-socks-address" { address = bareAddr; } ''
          ${pkgs.buildPackages.python3}/bin/python3 -I -c '
          import ipaddress, os, sys
          address = os.environ["address"]
          try:
              ipaddress.ip_address(address)
              valid = "%" not in address
          except ValueError:
              valid = False
          if not valid:
              sys.exit("Error: services.tor.client.socksListenAddress.addr must be a numeric "
                       f"IP address without a zone ID, like 127.0.0.1 or [::1], not {address!r}")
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
        listenStreams = [ listenAddress ];
        socketConfig = ipFilters // {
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
          # Expose only /run/tor-socks under /run, hiding local resolvers as well
          # as /run/tor (control socket and ClientOnionAuthDir) across Tor restarts.
          # Mask Tor's state dir (onion private keys) and bitcoinix secrets. A
          # connection can start the proxy before setup-secrets creates the
          # secrets dir, and a mask with `-` would then be skipped as long as the
          # proxy runs. So the proxy creates the dir first, like setup-secrets,
          # and both masks fail closed.
          ExecStartPre = optional maskSecrets "+${pkgs.coreutils}/bin/mkdir -p -m 0700 \"${secretsDir}\"";
          TemporaryFileSystem = "/run:mode=0755";
          BindReadOnlyPaths = [ socksDir ];
          InaccessiblePaths = [ "/var/lib/tor" ] ++ optional maskSecrets secretsDir;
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
