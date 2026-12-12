lib: pkgs: config:

with lib;

# See `man systemd.exec` and `man systemd.resource-control` for an explanation
# of the systemd-related options available through this file.
let
  addressTypes = import ./address-types.nix lib;
  self = {
  # Override daemon-specific network names, passing other names through unchanged.
  networkName = overrides:
    overrides.${config.services.bitcoind.network} or config.services.bitcoind.network;

  extraConfigDescription = ''
    User-supplied extraConfig options are unsupported by bitcoinix. They may
    override managed settings or bypass security checks. You take full
    responsibility for their correctness, security and compatibility with
    bitcoinix. Prefer dedicated NixOS options when available.
  '';

  extraConfigWarning = option: "${option} is non-empty. ${self.extraConfigDescription}";

  # These settings roughly follow systemd's "strict" security profile
  defaultHardening = {
      PrivateTmp = true;
      ProtectSystem = "strict";
      # `ProtectSystem` doesn't cover these with the settings below: /run stays
      # writable, and `PrivateDevices` bind-mounts the host's /dev/shm,
      # /dev/mqueue and /dev/hugepages read-write.
      # `ReadWritePaths`, `RuntimeDirectory` and `StateDirectory` still work below
      # these paths, and device nodes like /dev/null stay writable.
      ReadOnlyPaths = [ "/run" "/dev" ];
      ProtectHome = true;
      NoNewPrivileges = true;
      PrivateDevices = true;
      MemoryDenyWriteExecute = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectKernelLogs = true;
      ProtectClock = true;
      ProtectProc = "invisible";
      ProcSubset = "pid";
      ProtectControlGroups = true;
      RestrictAddressFamilies = "AF_UNIX AF_INET AF_INET6";
      RestrictNamespaces = true;
      LockPersonality = true;
      IPAddressDeny = "any";
      PrivateUsers = true;
      RestrictSUIDSGID = true;
      RemoveIPC = true;
      RestrictRealtime = true;
      ProtectHostname = true;
      CapabilityBoundingSet = "";
      # @system-service whitelist and docker seccomp blacklist (except for "clone"
      # which is a core requirement for systemd services)
      # @system-service is defined in src/shared/seccomp-util.c (systemd source)
      SystemCallFilter = [ "@system-service" "~add_key kcmp keyctl mbind move_pages name_to_handle_at personality process_vm_readv process_vm_writev request_key setns unshare userfaultfd" ];
      SystemCallArchitectures = "native";
  };

  allowNetlink = {
    RestrictAddressFamilies = self.defaultHardening.RestrictAddressFamilies + " AF_NETLINK";
  };

  nodejs = {
    # Required for JIT compilation
    MemoryDenyWriteExecute = false;
    # Required by nodejs >= 18
    SystemCallFilter = self.defaultHardening.SystemCallFilter ++ [ "@pkey" ];
  };

  # Local name-resolution helpers reachable over a Unix socket. The systemd IP
  # filter covers IP sockets only, so a service restricted to local addresses
  # must not use these: it then resolves names in-process, where `/etc/hosts`
  # still works and queries to IP resolvers meet the filter.
  #   /run/nscd              nscd / nsncd
  #   /run/systemd/resolve   systemd-resolved varlink socket
  #   /run/dbus              D-Bus system bus
  #   /run/avahi-daemon      Avahi (mDNS), only when the user enables it
  # `security.nix` creates the first three, so their masks fail closed: without
  # a `-` prefix a missing path stops the unit from starting. Avahi's module
  # creates its directory with tmpfiles, so it's masked only when Avahi is
  # enabled. Enabling Avahi then changes the restricted units, and the switch
  # restarts them with the mask.
  localResolverPaths = [ "/run/nscd" "/run/systemd/resolve" "/run/dbus" ]
    ++ optional config.services.avahi.enable "/run/avahi-daemon";

  # Allow takes precedence over Deny.
  allowLocalIPAddresses = let
    netns = config.nix-bitcoin.netns-isolation;
  in {
    IPAddressAllow = [
      "127.0.0.1/32"
      "::1/128"
    ]
    # The namespaces of the service and its peers, and the bridge with the
    # Tor SOCKS and i2pd SAM proxies
    ++ optional netns.enable "169.254.${toString netns.addressblock}.0/24";
    InaccessiblePaths = self.localResolverPaths;
  };
  allowAllIPAddresses = { IPAddressAllow = "any"; };
  allowTor = self.allowLocalIPAddresses;
  allowedIPAddresses = onlyLocal:
    if onlyLocal
    then self.allowLocalIPAddresses
    else self.allowAllIPAddresses;

  # Whether the Tor client is enabled, so Tor listens on its SOCKS ports
  torClientEnabled = config.services.tor.enable && config.services.tor.client.enable;
  # Returns `value`, a client setting derived from Tor's SOCKS port, only while
  # Tor listens there. Without the Tor client, the proxy can't work.
  requireTorClient = value:
    if !self.torClientEnabled then throw ''
      A service is configured to use Tor's SOCKS port (`services.tor.client.socksListenAddress`),
      but the Tor client is disabled, so Tor doesn't listen on it. Enable it with
      `services.tor = { enable = true; client.enable = true; };` (the `enable-tor` and
      `secure-node` presets do this), or set `tor.proxy = false;` for the service. To use a
      Tor SOCKS proxy outside `services.tor`, set the service's proxy option explicitly, such as
      `services.bitcoind.proxy`, `services.clightning.proxy`, `services.lnd.tor-socks` or
      `services.unbeholden-lnurl.settings.outbound_proxy`. See docs/upgrading/0.2.2.md.''
    else if !any (self.torSocksAccepts self.torClient) config.services.tor.settings.SOCKSPort then throw ''
      A service is configured to use Tor's SOCKS port `services.tor.client.socksListenAddress`
      (${self.bindAddressWithPort self.torClient.addr self.torClient.port}), but no entry of
      `services.tor.settings.SOCKSPort` listens there, so Tor doesn't accept connections on it.
      Add that address to `SOCKSPort` or set `services.tor.client.socksListenAddress` to one of its entries.''
    else value;

  tor = {
    proxy = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Whether to proxy outgoing connections with Tor. This needs the Tor client
        (`services.tor.enable` and `services.tor.client.enable`), which the
        `enable-tor` and `secure-node` presets enable.
      '';
    };
    enforce = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Whether to enforce Tor on this service by only allowing connections
        from and to localhost and, with netns-isolation, the network namespace
        addresses `169.254.<addressblock>.0/24`. The service also can't reach
        the local name-resolution sockets (nscd, systemd-resolved, D-Bus,
        Avahi), so glibc resolves names itself: from `/etc/hosts`, and through
        a resolver only if one listens on an allowed address.
      '';
    };
  };

  script = name: src: pkgs.writers.writeBash name ''
    set -eo pipefail
    ${src}
  '';

  # A program that runs its arguments as `user` when root starts it, and as the
  # caller otherwise. CLI wrappers use it to access a service's files with the
  # rights of the service user, which owns the dirs that hold them.
  # runuser keeps the environment, which `user` can read in /proc while the
  # command runs. So pass on only PATH and TERM.
  runAsUserIfRoot = user: pkgs.writers.writeBash "run-as-user-if-root" ''
    if [[ $EUID == 0 ]]; then
      exec ${pkgs.coreutils}/bin/env -i PATH="$PATH" ''${TERM:+"TERM=$TERM"} \
        ${pkgs.util-linux}/bin/runuser -u ${escapeShellArg user} -- "$@"
    fi
    exec "$@"
  '';

  # Used for ExecStart*
  # systemd sets HOME to the home of `User=` also for `+` commands. The service
  # user can write there, so tools like curl or jq would load config files from it
  # as root.
  rootScript = name: src: "+${self.script name ''
    export HOME=/var/empty
    ${src}
  ''}";

  # Bash code for preStart that sets `publicAddress` to the output of the
  # `getPublicAddressCmd` of `service`. `set -e` doesn't catch a failing `$(...)`
  # inside an `echo`, so this runs the command on its own. It also fails when the
  # command prints nothing. `)` is on a line of its own, so that a comment at the
  # end of `cmd` doesn't hide it.
  readPublicAddress = service: cmd: ''
    publicAddress=$(
      ${cmd}
    )
    if [[ ! $publicAddress ]]; then
      echo "Error: services.${service}.getPublicAddressCmd printed no address" >&2
      exit 1
    fi
  '';

  mkOnionService = map: {
    map = [ map ];
    version = 3;
  };

  # Convert a bind address, which may be a special INADDR_ANY address
  # (or bracketed IPv6), to a bare connectable address.
  address = addr: let
    bare = removePrefix "[" (removeSuffix "]" addr);
  in
    if bare == "0.0.0.0" then
      "127.0.0.1"
    else if bare == "::" || (builtins.match "[0:.]+" bare != null && self.isIPv6 bare) then
      "::1"
    else
      bare;

  # `host:port` strings and Tor targets need an IPv6 address in brackets
  bracketIPv6 = addr: if hasInfix ":" addr && !hasPrefix "[" addr then "[${addr}]" else addr;

  # Binding keeps wildcard addresses. Clients connect to the matching loopback.
  bindAddressWithPort = addr: port: "${self.bracketIPv6 addr}:${toString port}";
  connectAddress = addr: self.bracketIPv6 (self.address addr);
  addressWithPort = addr: port: self.bindAddressWithPort (self.address addr) port;

  # NixOS renders the SOCKSPort address verbatim, so IPv6 needs brackets on
  # input. A port on its own tells Tor to listen on IPv4 loopback.
  # Returns the bare bind address and port of a SOCKSPort entry, or null for
  # entries that aren't a fixed TCP port with a numeric address.
  torSocksListener = listen: let
    addr = if (listen.addr or null) == null then "127.0.0.1" else listen.addr;
    port = if isInt listen then listen else listen.port or null;
    bareAddr = removePrefix "[" (removeSuffix "]" addr);
  in if (listen.unix or null) == null
    && (self.isIPv4 addr || (isString addr && hasPrefix "[" addr && hasSuffix "]" addr && self.isIPv6 bareAddr))
    && self.types.nonZeroPort.check port
  then { addr = bareAddr; inherit port; }
  else null;
  # Whether the SOCKSPort entry `listen` accepts connections to `endpoint`
  # (`{ addr; port; }` with a bare numeric address): on the same port, at the
  # same address or at the wildcard address of its family. Tor sets IPV6_V6ONLY
  # on IPv6 listeners, so `[::]` doesn't accept IPv4.
  torSocksAccepts = endpoint: listen: let
    listener = self.torSocksListener listen;
    listenerBits = self.ipAddressBits listener.addr;
    endpointBits = self.ipAddressBits endpoint.addr;
  in listener != null && listener.port == endpoint.port
    && (listenerBits == endpointBits
      || (stringLength listenerBits == stringLength endpointBits && builtins.match "0+" listenerBits != null));
  torClient = let
    listener = self.torSocksListener config.services.tor.client.socksListenAddress;
  in if listener != null then listener // { addr = self.address listener.addr; }
  else throw "Set services.tor.client.socksListenAddress to a fixed TCP port and a numeric address, with brackets around IPv6 (for example [::1]).";

  # torify wrapper for the SOCKS proxy `proxy` (`ip:port`).
  # Related issue: https://github.com/NixOS/nixpkgs/issues/94236
  # torsocks reuses the application's socket when connecting to Tor, so
  # an IPv4 socket cannot connect to an IPv6 SOCKS listener. This also
  # affects its DNS requests, even with TORSOCKS_ENABLE_IPV6=1.
  mkTorify = proxy: let
    parts = builtins.match "([0-9.]+):([0-9]+)" proxy;
  in if parts == null || !self.isIPv4 (head parts) then
    throw "The torify wrapper (used by CLBOSS with Tor) requires an IPv4 SOCKS proxy, not ${proxy}: set services.clightning.proxy to an IPv4 address and port such as 127.0.0.1:9050, or, if it isn't set, services.tor.client.socksListenAddress.addr to an IPv4 address. Native SOCKS clients can still use IPv6. See docs/upgrading/0.2.2.md."
  else pkgs.writers.writeBashBin "torify" ''
    exec ${pkgs.tor}/bin/torify \
      --address ${head parts} --port ${last parts} \
      "$@"
  '';

  # Predicates and option types for network addresses, ranges, hosts and ports.
  inherit (addressTypes) mkAddressType ipAddressBits isIPv4 isIPv6 isIPAddress;
  # Extends `lib.types`, so that `types.port` still works in code under
  # `with config.nix-bitcoin.lib;`, where the innermost `with` wins
  types = lib.types // addressTypes.types;

  optionalAttr = cond: name: if cond then name else null;

  mkCertExtraAltNames = cert:
    builtins.concatStringsSep "," (
      (map (domain: "DNS:${domain}") cert.extraDomains) ++
      (map (ip: "IP:${ip}") cert.extraIPs)
    );

  test = {
    mkIfTest = test: mkIf (config.tests.${test} or false);
  };

  mkAlias = default: mkOption {
    internal = true;
    readOnly = true;
    inherit default;
  };

}; in self
