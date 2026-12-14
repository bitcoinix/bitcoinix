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

  tor = {
    proxy = mkOption {
      type = types.bool;
      default = false;
      description = "Whether to proxy outgoing connections with Tor.";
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

  # Tor binds this Unix socket while systemd holds the TCP SOCKS address and
  # port and relays them to it (modules/tor-socks-proxy.nix)
  torSocksRelaySocket = "/run/tor-socks/socks";

  # NixOS renders the SOCKSPort address verbatim, so IPv6 needs brackets on
  # input. A port on its own tells Tor to listen on IPv4 loopback.
  torClient = let
    listen = config.services.tor.client.socksListenAddress;
    addr = if (listen.addr or null) == null then "127.0.0.1" else listen.addr;
    port = if isInt listen then listen else listen.port or null;
    bareAddr = removePrefix "[" (removeSuffix "]" addr);
  in if elem (listen.unix or null) ([ null ]
      # The relay holds the TCP port only while Tor's client runs
      ++ optional (config.services.tor.enable && config.services.tor.client.enable) self.torSocksRelaySocket)
    && (self.isIPv4 addr || (isString addr && hasPrefix "[" addr && hasSuffix "]" addr && self.isIPv6 bareAddr))
    && self.types.nonZeroPort.check port
  # Tor's port listens on `bindAddr`. Clients connect to `addr`, which is
  # loopback in place of 0.0.0.0 or ::.
  then { addr = self.address bareAddr; bindAddr = bareAddr; inherit port; }
  else throw "Set services.tor.client.socksListenAddress to a fixed TCP port and a numeric address, with brackets around IPv6 (for example [::1]).";

  # The socket units that hold Tor's SOCKS port, for a service with this SOCKS
  # proxy to bind to. Any proxy binds, also one set without `tor.proxy`,
  # unless it's clearly another endpoint. Comparing strings isn't enough,
  # because Tor's address can be spelled in more than one way. Without the
  # units, this doesn't read `torClient`, which throws for an address that
  # clients can't use.
  torSocksUnitsFor = proxy: let units = config.nix-bitcoin.torSocksUnits; in
    optionals (units != [] && proxy != null && !self.isOtherSocksEndpoint proxy) units;

  # RFC 3986 userinfo: percent-encode reserved characters such as @ and /.
  # Without `?`, `#` or a newline, a URL parser finds the same host.
  urlUserinfo = "([a-zA-Z0-9._~!$&'()*+,;=:-]|%[0-9a-fA-F]{2})*";

  # Whether a SOCKS proxy is clearly not Tor's SOCKS port. It must be
  # `addr:port`, `[ipv6]:port` or a URL `scheme://[user[:password]@]host:port`
  # with a strict numeric address, and differ from Tor's endpoint in its port
  # or its address. An address that can reach more than itself never differs:
  # the unspecified address reaches every local address, and an IPv4-mapped
  # or IPv4-compatible IPv6 address can reach an IPv4 address. Anything else
  # counts as Tor's port.
  isOtherSocksEndpoint = proxy: let
    parts = if isString proxy then builtins.match
      "([a-zA-Z][a-zA-Z0-9+.-]*://(${self.urlUserinfo}@)?)?(\\[([^]]*)]|([^]:@/[]*)):([1-9][0-9]{0,4})" proxy
      else null;
    ipv6 = elemAt parts 4;
    ipv4 = elemAt parts 5;
    port = toInt (elemAt parts 6);
    tor = self.torClient;
    bits = self.ipAddressBits (if ipv6 != null then ipv6 else ipv4);
    torBits = self.ipAddressBits tor.bindAddr;
    zeros = n: concatStrings (replicate n "0");
    # ::ffff:0:0/96 and ::/96. ::1 is in ::/96 too, but reaches only itself.
    v4InV6 = [ (zeros 80 + concatStrings (replicate 16 "1")) (zeros 96) ];
    reachesMore = b: !hasInfix "1" b
      || stringLength b == 128 && elem (substring 0 96 b) v4InV6 && b != zeros 127 + "1";
  in parts != null && (if ipv6 != null then self.isIPv6 ipv6 else self.isIPv4 ipv4) && port <= 65535
    && (port != tor.port || !reachesMore bits && !reachesMore torBits && bits != torBits);

  # Whether bitcoind's `extraConfig` has a key that can point bitcoind at Tor's
  # SOCKS port or i2pd's SAM port: a key that contains `proxy`, `onion`,
  # `i2psam`, `includeconf` or `settings`, also with a section or `no` prefix
  # like `main.proxy` or `noproxy`. It reads the keys like bitcoind's parser
  # (GetConfigOptions in src/common/config.cpp): it drops comments, trims
  # spaces, tabs, CR and LF, and skips empty and [section] lines.
  bitcoindConfigSetsPorts = extraConfig: any (line: let
      setting = trim (head (splitString "#" line));
      key = toLower (trim (head (splitString "=" setting)));
    in setting != "" && !(hasPrefix "[" setting && hasSuffix "]" setting)
      && any (word: hasInfix word key) [ "proxy" "onion" "i2psam" "includeconf" "settings" ])
    (splitString "\n" extraConfig);

  # Whether a unit's `serviceConfig` or `socketConfig` may give its listeners a
  # network of their own, which leaves the host's ports free: a network
  # namespace or a bound interface or device. systemd's parser accepts
  # spellings that bitcoinix doesn't follow, like whitespace, escapes, line
  # continuations and an invalid value that keeps an earlier one. So bitcoinix
  # reads only a missing setting or one plain unset value, and refuses the rest.
  # `JoinsNamespaceOf` alone doesn't change the network namespace
  # (systemd.unit(5)).
  ownNetwork = unitConfig: let
    unset = {
      PrivateNetwork = [ false "no" "false" "0" "off" ];
      NetworkNamespacePath = [ "" ];
      BindNetworkInterface = [ "" ];
      BindToDevice = [ "" ];
    };
    isUnset = key: let values = toList unitConfig.${key}; in
      length values == 1 && elem (head values) unset.${key};
  in any (key: unitConfig ? ${key} && !isUnset key) (attrNames unset);

  # The settings of a daemon's unit that apply to its own listening sockets.
  # systemd creates a socket unit's listener in that unit's cgroup, so a socket
  # unit that holds the daemon's port takes them over. It takes only the IP
  # filters of the BPF programs, because other hooks and `SocketBindDeny` would
  # restrict the socket's own bind. It takes `NFTSet` as it is, because systemd
  # adds a socket unit to a set only for the cgroup source.
  listenerSettings = serviceConfig:
    filterAttrs (key: _: elem key [
      "Slice" "IPAddressAllow" "IPAddressDeny" "IPIngressFilterPath" "IPEgressFilterPath"
      "RestrictNetworkInterfaces" "NFTSet"
    ]) serviceConfig
    // optionalAttrs (serviceConfig ? BPFProgram) {
      # `listenerSettingsArePlain` refuses a program that isn't a string
      BPFProgram = filter (program: isString program && (hasPrefix "ingress:" program || hasPrefix "egress:" program))
        (toList serviceConfig.BPFProgram);
    };
  # A short hash of a listening address and its settings, for the name of a
  # socket unit that holds a daemon's port. `toString` keeps a path literal
  # out of the store.
  listenerHash = address: settings: substring 0 8 (builtins.hashString "sha256"
    (builtins.toJSON [ address (mapAttrs (_: value: map toString (toList value)) settings) ]));
  # systemd adds a unit to its nftables sets when it starts, and skips a set
  # that doesn't exist yet
  listenerUnitAfter = settings:
    optional (settings ? NFTSet && config.networking.nftables.enable) "nftables.service";
  # bitcoinix copies the listener settings to the socket unit line by line, so
  # it accepts only spellings that it can copy unchanged: no specifier like %p,
  # which would resolve to the socket unit's name, no escape and no line break.
  # It picks the IP filters among the BPF programs by their type, so each must
  # be a plain `type:path`.
  listenerSettingsArePlain = serviceConfig: let
    plain = value: isString value && !any (char: hasInfix char value) [ "%" "\\" "\n" "\r" ];
  in all (value: plain (toString value)) (concatMap toList (attrValues (self.listenerSettings serviceConfig)))
    && all (program: plain program && builtins.match "[a-z][a-z0-9_]*:[^[:space:]]+" program != null)
      (toList (serviceConfig.BPFProgram or []));

  # Predicates and option types for network addresses, ranges, hosts and ports.
  inherit (addressTypes) mkAddressType ipAddressBits isIPv4 isIPv6 isIPAddress;
  # Extends `lib.types`, so that `types.port` still works in code under
  # `with config.nix-bitcoin.lib;`, where the innermost `with` wins
  types = lib.types // addressTypes.types;

  optionalAttr = cond: name: if cond then name else null;

  # A path for systemd path lists like `ReadWritePaths` and for tmpfiles rules.
  # Both split at whitespace, unquote the words and expand `%` specifiers, so
  # quote the path to keep it one word. Exec lines also expand `$`, see
  # `utils.escapeSystemdExecArg`.
  unitPath = path: ''"${replaceStrings [ "\\" "\"" "%" ] [ "\\\\" "\\\"" "%%" ] path}"'';

  # The path that the kernel opens for the absolute `path`. The kernel drops
  # empty parts and `.`, applies `..`, and follows the /var/run -> /run link
  # that NixOS always has where the walk reaches it. Other links stay as they are.
  resolvePath = path: "/" + concatStringsSep "/" (foldl' (dirs: part:
    if part == "" || part == "." then dirs
    else if part == ".." then (if dirs == [] then [] else init dirs)
    else let next = dirs ++ [ part ]; in if next == [ "var" "run" ] then [ "run" ] else next
  ) [] (splitString "/" path));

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
