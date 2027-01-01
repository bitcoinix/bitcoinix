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
  # Why Tor doesn't listen on its SOCKS port `torClient`, or why bitcoinix can't
  # check that it does, as `{ reason; fix; }`, or null while it does. Throws if
  # `socksListenAddress` isn't usable at all.
  torClientProblem = let
    socksPorts = self.torSocksPorts;
    includes = self.torIncludes;
    continued = self.torContinuedLines;
    portLines = self.torSocksPortLines;
    unreadable = filter (value: value ? unreadable) socksPorts;
    refused = filter (value: value ? refused) socksPorts;
    # The SocksPort values `entries` hold under `name`
    values = name: entries: "SocksPort value${optionalString (length entries > 1) "s"} "
      + concatMapStringsSep ", " (entry: builtins.toJSON entry.${name}) entries;
    endpoint = self.bindAddressWithPort self.torClient.addr self.torClient.port;
    torrc = "the torrc that NixOS generates from `services.tor.settings`";
  in if !self.torClientEnabled then {
      reason = "the Tor client is disabled, so Tor doesn't listen on it.";
      fix = ''
        Enable it with `services.tor = { enable = true; client.enable = true; };` (the
        `enable-tor` and `secure-node` presets do this), or set `tor.proxy = false;` for the
        service. To use a Tor SOCKS proxy outside `services.tor`, set the service's proxy option
        explicitly, such as `services.bitcoind.proxy`, `services.clightning.proxy`,
        `services.lnd.tor-socks` or `services.unbeholden-lnurl.settings.outbound_proxy`.'';
    }
    # With bitcoinix's relay, systemd holds the TCP port, and the check-tor-socks-torrc
    # build check makes sure that Tor listens on the relay's socket.
    else if config.nix-bitcoin.torSocksUnits != [] then null
    # `seq` makes an unusable `socksListenAddress` throw here, not in the
    # returned message.
    else builtins.seq self.torClient (
      if includes != [] then {
        reason = "${torrc} has a `%include` line (${concatStringsSep ", " includes}), and bitcoinix can't check the SocksPort lines of included files.";
        fix = "Remove that setting and set Tor's SocksPort lines in `services.tor.settings`.";
      }
      else if continued != [] then {
        reason = "a value of ${torrc} continues its line with a backslash before the newline (${concatStringsSep ", " continued}), so Tor also reads the next lines as part of it, and bitcoinix can't check which SocksPort lines Tor reads.";
        fix = "Remove the backslash before the end of the line or before a newline in these values.";
      }
      else if portLines != [] then {
        reason = "${torrc} assigns a value to SocksPortLines (${concatStringsSep ", " portLines}), which Tor refuses, so Tor doesn't start.";
        fix = "Remove that setting and set Tor's SocksPort lines with `services.tor.settings.SOCKSPort`.";
      }
      # Tor refuses a SocksPort value that it can't parse, and then doesn't
      # start. It resolves a host name, which bitcoinix can't check.
      else if unreadable != [] then {
        reason = "bitcoinix can't read the ${values "unreadable" unreadable} of ${torrc}, so it can't check that Tor listens on it (${endpoint}). Tor refuses some such values and then doesn't start.";
        fix = ''
          Write each SocksPort value as a port or as a numeric address and port, such as 127.0.0.1:9150, without
          quotes and optionally followed by flags, or remove it.'';
      }
      else if refused != [] then {
        reason = "Tor refuses the flags of the ${values "refused" refused} of ${torrc}, so Tor doesn't start.";
        fix = "Fix or remove these flags, as SocksPort in the tor(1) manual describes.";
      }
      # Like port_parse_config in Tor's src/app/config/config.c
      else if elem 0 socksPorts && any (value: value != 0) socksPorts then {
        reason = "${torrc} has a SocksPort line with port 0 next to SocksPort lines that listen, which Tor refuses, so Tor doesn't start.";
        fix = "Remove the SocksPort line with port 0.";
      }
      # Without a SocksPort line in the torrc, Tor listens on its default port
      # 127.0.0.1:9050.
      else if !any (self.torSocksAccepts self.torClient) (if socksPorts == [] then [ 9050 ] else socksPorts) then {
        reason = if socksPorts == []
          then "${torrc} has no SocksPort line, so Tor listens only on its default port 127.0.0.1:9050, not on ${endpoint}."
          else "no SocksPort line of ${torrc} listens on it (${endpoint}), so Tor doesn't accept connections there.";
        fix = ''
          Add that address to `services.tor.settings.SOCKSPort`, set `services.tor.client.socksListenAddress` to the address of
          a SocksPort line, or drop `services.tor.client.socksListenAddress.unix = null;` and a `lib.mkForce` on
          `services.tor.settings.SOCKSPort`, which removes the socket of bitcoinix's relay, so that bitcoinix holds the port.'';
      }
      else null);
  # Returns `value`, a client setting derived from Tor's SOCKS port, only while
  # Tor listens there, as far as bitcoinix can check. Otherwise, the proxy can't work.
  requireTorClient = value: let problem = self.torClientProblem; in
    if problem == null then value else throw ''
      A service is configured to use Tor's SOCKS port (`services.tor.client.socksListenAddress`),
      but ${problem.reason}
      ${problem.fix} See docs/upgrading/0.2.2.md.'';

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

  # Bash code for root scripts that run commands as users who may be compromised.
  # It defines `runAs <user> <command>...`, which prints the command's output.
  # The user can stop the command, or change what it talks to. So root bounds the
  # size of each output and the time of all calls together, `seconds` from here on.
  # `task` completes the error message "Timed out ...".
  runAsBounded = { seconds, task }: let
    coreutils = "${pkgs.coreutils}/bin";
    utilLinux = "${pkgs.util-linux}/bin";
    # clightning's `showrunes` also lists revoked runes, and needs about 12 KiB for
    # each rune with many methods. Root's bash and jq process 4 MiB in about a second.
    maxOutputMiB = 4;
  in ''
    # Seconds since boot, which don't jump when the wall clock changes
    read -r up _ < /proc/uptime
    deadline=$(( ''${up%.*} + ${toString seconds} ))
    # - The output goes to a file, because a stopped command would hold a pipe open.
    # - `setpriv` execs the command, so `timeout` watches it directly. `runuser` would
    #   stay in between, and stop itself when the command is stopped.
    # - `env -i` keeps the caller's environment from the user.
    # - `env -C /`, because `find` fails when the user can't access the working directory.
    # - lightning-cli ignores write errors, so the signal must end it at the size limit.
    runAs() (
      user=$1
      shift
      gid=$(${coreutils}/id -g "$user") || exit
      read -r up _ < /proc/uptime || exit
      remaining=$(( deadline - ''${up%.*} ))
      status=124
      if (( remaining > 0 )); then
        output=$(${coreutils}/mktemp) || exit
        trap '${coreutils}/rm -f "$output"' EXIT
        status=0
        ${coreutils}/timeout -k 2 "$remaining" \
          ${coreutils}/env -C / -i --default-signal=XFSZ PATH="$PATH" HOME=/var/empty \
          ${utilLinux}/prlimit --fsize=${toString (maxOutputMiB * 1024 * 1024)} \
          ${utilLinux}/setpriv --reuid="$user" --regid="$gid" --init-groups \
          -- "$@" > "$output" || status=$?
        # With status 1, lightning-cli prints lightningd's error, which the callers show
        if (( status <= 1 )); then
          ${coreutils}/cat "$output" || exit
        fi
      fi
      case $status in
        124|137) echo "Error: Timed out ${task}." >&2 ;;
        # 128 + SIGXFSZ
        153) echo "Error: The output of '$1' exceeds ${toString maxOutputMiB} MiB." >&2 ;;
      esac
      exit "$status"
    )
  '';

  # Bash code for root scripts that copy a credential to a dir of `user`.
  # The source dir can be writable by the user that owns the source, and the
  # destination dir by `user`, so either of them could place symlinks there.
  # So never access paths in these dirs as root:
  # - Read the source as the user that owns it (`runuser`), into "$tmpFile",
  #   a file in a fresh dir that only root can write to.
  # - Install the file to its destination with `installAsUser <dest>`, which
  #   runs as `user`. This only grants `user` rights it already has.
  #   `install --compare` doesn't rewrite unchanged files.
  installAsUser = user: group: ''
    umask 077
    tmpDir=$(mktemp -d)
    trap 'rm -rf "$tmpDir"' EXIT
    # Let `user` access "$tmpFile" (owned by `user`, mode 600), but not list the dir
    chmod 711 "$tmpDir"
    tmpFile=$tmpDir/file
    installAsUser() {
      chown ${user}:${group} "$tmpFile"
      ${pkgs.util-linux}/bin/runuser -u ${user} -- install --compare -m 640 -D "$tmpFile" "$1"
    }
  '';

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
  # Returns the bare bind address and port of a SOCKSPort entry, or null for
  # entries that aren't a fixed TCP port with a numeric address.
  torSocksListener = listen: let
    addr = if (listen.addr or null) == null then "127.0.0.1" else listen.addr;
    port = if isInt listen then listen else listen.port or null;
    bareAddr = removePrefix "[" (removeSuffix "]" addr);
  in if elem (listen.unix or null) ([ null ]
      # The relay holds the TCP port only while Tor's client runs
      ++ optional (config.services.tor.enable && config.services.tor.client.enable) self.torSocksRelaySocket)
    && (self.isIPv4 addr || (isString addr && hasPrefix "[" addr && hasSuffix "]" addr && self.isIPv6 bareAddr))
    && self.types.nonZeroPort.check port
  then { addr = bareAddr; inherit port; }
  else null;
  # The SocksPort values that Tor uses from the torrc that NixOS generates from
  # `services.tor.settings` and its onion services' settings, in that order,
  # read like modules/tor-socks-proxy/check-torrc.py reads them: Tor takes a
  # key for the option whose name it matches or starts, ignoring case, and a key
  # with a leading `/` clears the option. An empty list means that the torrc has
  # no SocksPort line. Lines that a newline in a value or key adds, and keys
  # that whitespace in a key adds, aren't covered. `torContinuedLines` covers
  # lines that a continued line takes in. Each value is an entry for
  # `torSocksAccepts`.
  torSocksPorts = let
    tor = config.services.tor;
    # NixOS writes no line for null or "", and a line for each list element
    lines = settings: concatLists (mapAttrsToList (key: value: let option = self.torSocksOption key; in
      optionals (elem option [ "socksport" "socksportlines" "__socksport" ] && !(value == null || value == ""))
        (if hasPrefix "/" (self.torWithoutCRs key) then optional (toList value != []) { clear = true; }
        # torSocksPortLines covers a value for SocksPortLines, which Tor refuses
        else optionals (option != "socksportlines") (map (value: { inherit value; }) (toList value)))
    ) settings);
    values = foldl' (values: line: if line ? clear then [] else values ++ [ line.value ]) []
      (lines tor.settings ++ concatLists (mapAttrsToList (_: onion: lines onion.settings) tor.relay.onionServices));
  in concatMap self.torSocksValue values;
  # The options of `services.tor.settings` and its onion services' settings that
  # write a `%include` line, which Tor takes with a leading `+` or `/` too
  # (config_get_lines_aux in src/lib/encoding/confline.c)
  torIncludes = let
    tor = config.services.tor;
    includes = prefix: settings: map (key: "${prefix}.${builtins.toJSON key}") (filter (key: let value = settings.${key}; in
      elem (self.torWithoutCRs key) [ "%include" "+%include" "/%include" ] && !(value == null || value == "" || value == []))
      (attrNames settings));
  in includes "services.tor.settings" tor.settings ++ concatLists (mapAttrsToList (name: onion:
    includes "services.tor.relay.onionServices.${name}.settings" onion.settings) tor.relay.onionServices);
  # The settings of `services.tor.settings` and its onion services, and the
  # onion services' paths, whose value continues its line: Tor joins a line that
  # ends with a backslash, unless a `#` comes before it, with the next one, and
  # after that also joins the line after a comment. So it can take in the
  # lines of the next settings. A value that `torValueText` doesn't render
  # counts if one of its strings does. ServerTransportPlugin is rendered like
  # NixOS does, which reads `exec` only when `transports` isn't empty.
  torContinuedLines = let
    tor = config.services.tor;
    strings = value: if isString value then [ value ]
      else if isList value then concatMap strings value
      else if isAttrs value && !isDerivation value then concatMap strings (attrValues value)
      else [];
    continues = key: value: let
      text = if key == "ServerTransportPlugin" && isAttrs value && value ? transports
        then self.torWithoutCRs (optionalString (value.transports != [])
          "${concatStringsSep "," value.transports} exec ${value.exec}")
        else self.torValueText value;
    in if text != null then self.torContinues text
      else any (string: self.torContinues (self.torWithoutCRs string)) (strings value);
    continued = prefix: settings: map (key: "${prefix}.${builtins.toJSON key}")
      (filter (key: any (continues key) (toList settings.${key})) (attrNames settings));
  in continued "services.tor.settings" tor.settings ++ concatLists (mapAttrsToList (name: onion:
    optional (continues "" (toString onion.path)) "services.tor.relay.onionServices.${name}.path"
    ++ continued "services.tor.relay.onionServices.${name}.settings" onion.settings) tor.relay.onionServices);
  # Whether Tor continues a line of the value `text` (without CRs) onto the next
  # line, like parse_config_line_from_str_verbose in src/lib/encoding/confline.c:
  # a backslash right before a newline, including the one that NixOS writes
  # after the value, on a line without `#`
  torContinues = text: any (line: !hasInfix "#" line && hasSuffix "\\" line) (splitString "\n" text);
  # Tor drops every CR of the torrc before it reads it (read_file_to_str in
  # src/lib/fs/files.c), also in keys
  torWithoutCRs = replaceStrings [ "\r" ] [ "" ];
  # The lowercase SOCKS option that Tor takes the key of a torrc line for, like
  # check-torrc.py's OPTIONS: the option whose name the key, without a leading
  # `+` or `/`, matches or starts, ignoring case, or null for other options
  torSocksOption = rawKey: let
    key = self.torWithoutCRs rawKey;
    # With the shortest key that Tor takes for each
    options = [ [ "sockspolicy" "socksp" ] [ "socksport" "sockspor" ]
      [ "socksportlines" "socksportl" ] [ "__socksport" "__so" ] ];
    name = toLower (if hasPrefix "/" key || hasPrefix "+" key then substring 1 (stringLength key) key else key);
    matching = filter (option: stringLength name >= stringLength (last option) && hasPrefix name (head option)) options;
  in if matching == [] then null else head (head matching);
  # The options of `services.tor.settings` and its onion services' settings that
  # assign a value to SocksPortLines, which Tor refuses ("Cannot assign directly
  # to virtual option"), also when a later line clears SocksPort. A key with a
  # leading `/` clears the option, and Tor skips an empty value: whitespace, a
  # comment or "". check-torrc.py skips these lines.
  torSocksPortLines = let
    tor = config.services.tor;
    assigns = prefix: settings: map (key: "${prefix}.${builtins.toJSON key}") (filter (key: let value = settings.${key}; in
      self.torSocksOption key == "socksportlines" && !hasPrefix "/" (self.torWithoutCRs key) && value != null
      && any (value: let text = self.torValueText value; in
        text == null || builtins.match "[ \t]*(\"\"[ \t]*)?(#.*)?[ \t\n\r]*" text == null) (toList value))
      (attrNames settings));
  in assigns "services.tor.settings" tor.settings ++ concatLists (mapAttrsToList (name: onion:
    assigns "services.tor.relay.onionServices.${name}.settings" onion.settings) tor.relay.onionServices);
  # The text of a torrc value as NixOS writes it (mkValueString in
  # nixos/modules/services/security/tor.nix), as Tor reads it, without CRs: a
  # socket as `unix:path flags` and an attribute set with a port as
  # `[addr:]port flags`, or null for a value that this doesn't render
  torValueText = value: let
    flagsList = isList (value.flags or []) && all isString (value.flags or []);
    flagsText = optionalString ((value.flags or []) != []) (" " + concatStringsSep " " value.flags);
    text = if isInt value then toString value
      else if isBool value then (if value then "1" else "0")
      else if isString value then value
      else if isAttrs value && (value.unix or null) != null && flagsList then
        "unix:${toString value.unix}" + flagsText
      else if isAttrs value && (value.port or null) != null && flagsList
        && ((value.addr or null) == null || isString value.addr) then
        optionalString ((value.addr or null) != null) "${value.addr}:" + toString value.port + flagsText
      else null;
  in if text == null then null else self.torWithoutCRs text;
  # A SocksPort value as entries for `torSocksAccepts`, like check-torrc.py's
  # `listener` and Tor's port_parse_config: none for an empty value, which Tor
  # skips, the port for a port on 127.0.0.1, where 0 disables Tor's SOCKS port,
  # `{ addr; port; }` for a numeric address, `{ unix; }` or `{ auto; }` for a
  # socket or a port that Tor picks, `{ unreadable; }` for a value that this
  # doesn't read, such as a host name, which no endpoint matches, or
  # `{ refused; }` for a value whose flags Tor refuses. These hold the text that
  # NixOS writes for an attribute set, which is read like a string, as Tor reads
  # the line.
  torSocksValue = value: let
    text = self.torValueText value;
    # tor_parse_long in base 10
    parseLong = low: high: text: let
      parts = builtins.match "([+-]?)0*([0-9]{1,5})" text;
      number = toIntBase10 (last parts) * (if head parts == "-" then -1 else 1);
    in if parts != null && number >= low && number <= high then number else null;
    # Tor's line ends at a newline, without trailing whitespace. A value with a
    # newline before other text adds lines.
    line = builtins.match "([^\n\r]*[^ \t\n\r])?[ \t\n\r]*" text;
    trimmed = if head line == null then "" else head line;
    # Tor ends a value without quotes at `#`
    uncommented = head (builtins.match "([^#]*).*" trimmed);
    # The address and port, then the flags, which Tor splits at whitespace
    addrPortFlags = builtins.match "[ \t]*([^ \t]*)(.*)" uncommented;
    addrPort = head addrPortFlags;
    # Tor splits flags at any whitespace. Others than space and tab aren't read.
    flags = filter (flag: isString flag && flag != "") (builtins.split "[ \t]+" (last addrPortFlags));
    lower = toLower addrPort;
    numeric = host: self.isIPv4 host
      || (hasPrefix "[" host && hasSuffix "]" host && self.isIPv6 (removePrefix "[" (removeSuffix "]" host)));
    port = parseLong 0 65535 addrPort;
    hostPort = builtins.match "(.*):([^:]*)" addrPort;
    host = head hostPort;
    hostPortNumber = parseLong 1 65535 (last hostPort);
    unreadable = if text == null then value else text;
    refused = unreadable;
  in
    # A value that starts with a quote is quoted, with escapes. A backslash
    # right before the newline that ends the line, unless a `#` comes first,
    # continues the line. Tor takes other backslashes as they are.
    if text == null || line == null || builtins.match "[ \t]*(unix:)?\".*" trimmed != null
      || self.torContinues text then [ { inherit unreadable; } ]
    else if addrPort == "" then []
    else if builtins.match "[ \t!-~]*" (last addrPortFlags) == null then [ { inherit unreadable; } ]
    else if self.torSocksFlagsRefused (hasPrefix "unix:" addrPort) flags then [ { inherit refused; } ]
    else if hasPrefix "unix:" addrPort then
      (if addrPort == "unix:" then [ { inherit unreadable; } ] else [ { unix = removePrefix "unix:" addrPort; } ])
    else if lower == "auto" || (hasSuffix ":auto" lower && numeric (removeSuffix ":auto" lower)) then [ { auto = value; } ]
    else if port != null then [ port ]
    else if hostPort != null && hostPortNumber != null && numeric host then [ { addr = host; port = hostPortNumber; } ]
    else [ { inherit unreadable; } ];
  # Whether Tor refuses a SocksPort line, on a Unix socket if `unix`, with these
  # flags, like port_parse_config in Tor's src/app/config/config.c, starting
  # from port_cfg_new. Tor ignores flags that it doesn't know, and takes a flag
  # with the prefix "No" to unset it.
  torSocksFlagsRefused = unix: flags: let
    step = state: flag: let
      lower = toLower flag;
      group = builtins.match "sessiongroup=([+-]?)0*([0-9]{1,10})" lower;
      groupNumber = toIntBase10 (last group);
      groupValid = group != null && groupNumber <= 2147483647 && (head group != "-" || groupNumber == 0);
      no = hasPrefix "no" lower;
      name = if no then substring 2 (stringLength lower) lower else lower;
      # Tor drops a trailing "s" of an isolation flag
      singular = if hasSuffix "s" name then substring 0 (stringLength name - 1) name else name;
    in if hasPrefix "sessiongroup=" lower then
        state // { refused = state.refused || !groupValid || state.group; group = true; }
      else if elem name [ "groupwritable" "worldwritable" "relaxdirmodecheck" ] then state // { unixOnly = true; }
      else if name == "ipv4traffic" then state // { ipv4 = !no; }
      else if name == "ipv6traffic" then state // { ipv6 = !no; }
      else if name == "dnsrequest" then state // { dns = !no; }
      else if name == "oniontraffic" then state // { onion = !no; }
      else if name == "oniontrafficonly" then (if no then state else state // { ipv4 = false; ipv6 = false; dns = false; })
      else if name == "keepaliveisolatesocksauth" then state // { keepAlive = !no; }
      else if singular == "isolatesocksauth" then state // { socksAuth = !no; }
      else state;
    result = foldl' step { refused = false; group = false; unixOnly = false; ipv4 = true; ipv6 = true;
      dns = true; onion = true; keepAlive = false; socksAuth = true; } flags;
  in result.refused
    || (!result.ipv4 && !result.ipv6 && !result.onion)
    || (result.dns && !result.ipv4 && !result.ipv6)
    || (result.unixOnly && !unix)
    || (result.keepAlive && !result.socksAuth);
  # Whether the SOCKSPort entry `listen`, with Tor binding its TCP port itself,
  # accepts connections to `endpoint` (`{ addr; port; }` with a bare numeric
  # address): on the same port, at the same address or at the wildcard address
  # of its family. Tor sets IPV6_V6ONLY on IPv6 listeners, so `[::]` doesn't
  # accept IPv4, and a connection to an IPv4-mapped IPv6 address is IPv4.
  torSocksAccepts = endpoint: listen: let
    listener = if isAttrs listen && (listen.unix or null) != null then null
      else self.torSocksListener listen;
    listenerBits = self.ipAddressBits listener.addr;
    bits = self.ipAddressBits endpoint.addr;
    endpointBits = if hasPrefix (concatStrings (replicate 80 "0" ++ replicate 16 "1")) bits
      then substring 96 32 bits else bits;
  in listener != null && listener.port == endpoint.port
    && (listenerBits == endpointBits
      || (stringLength listenerBits == stringLength endpointBits && builtins.match "0+" listenerBits != null));
  # Tor's port listens on `bindAddr`. Clients connect to `addr`, which is
  # loopback in place of 0.0.0.0 or ::.
  torClient = let
    listener = self.torSocksListener config.services.tor.client.socksListenAddress;
  in if listener != null then { addr = self.address listener.addr; bindAddr = listener.addr; inherit (listener) port; }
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

  # Check the `Slice` of a socket unit that holds a daemon's port (`null` means
  # systemd's default `system.slice`). Accepts only an unset `Slice` (`null` or
  # `[]`) or one plain, well-formed slice name, also as a one-element list.
  # Then reads that slice, its dash-prefix drop-ins (like `nb-.slice` for
  # `nb-dash.slice`) and every parent slice up to `-.slice` in
  # `config.systemd.slices` (matched by both the unit `name` NixOS writes and
  # any `aliases`). `BindNetworkInterface` there binds the held socket to one
  # interface. bitcoinix reads it the same way `ownNetwork` does: only a
  # missing setting or one plain `""` counts as unset. systemd creates the
  # listener in the socket unit's cgroup, so `SocketBindDeny` or a `BPFProgram`
  # hook that runs when a socket is created, configured or bound there can
  # block the socket's own bind.
  # Returns `{ ok = true; }`, or `ok = false` with the first problem of
  # `invalidSlice = <value>`, `boundSlice = "<unit>"` and
  # `bindPolicySlice = "<unit>"`.
  listenerSliceCheck = value: let
    # NixOS writes a `Slice=` line for each list element and none for an empty
    # list, so `[]` keeps systemd's default and `[ name ]` is `name`
    slice = if value == [] then null
      else if isList value && length value == 1 && isString (head value) then head value
      else value;
    isValidSlice = isString slice
      && stringLength slice <= 255
      && builtins.match "[A-Za-z0-9:_.-]+\\.slice" slice != null
      && (slice == "-.slice" || (
        let parts = splitString "-" (removeSuffix ".slice" slice);
        in parts != [] && !elem "" parts
      ));
    effectiveSlice = if slice == null then "system.slice" else slice;
    candidates =
      if effectiveSlice == "-.slice" then [ "-.slice" ]
      else let
        parts = splitString "-" (removeSuffix ".slice" effectiveSlice);
        n = length parts;
        # For a-b-c.slice: a-b-c.slice, a-b-.slice (drop-in), a-b.slice, a-.slice (drop-in), a.slice, -.slice
        chain = concatLists (genList (i: let
          prefix = concatStringsSep "-" (take (n - i) parts);
        in [ "${prefix}.slice" ]
          ++ optional (n - i > 1) "${concatStringsSep "-" (take (n - i - 1) parts)}-.slice") n);
      in chain ++ [ "-.slice" ];
    slicesByName = foldl' (acc: def:
      let sc = def.sliceConfig or {}; in
      foldl' (acc': unitName:
        acc' // { ${unitName} = (acc'.${unitName} or []) ++ [ sc ]; }
      ) acc ([ def.name ] ++ (def.aliases or []))
    ) {} (attrValues config.systemd.slices);
    sliceConfigBinds = sc: let values = toList sc.BindNetworkInterface; in
      sc ? BindNetworkInterface && !(length values == 1 && head values == "");
    sliceBinds = unitName: any sliceConfigBinds (slicesByName.${unitName} or []);
    bound = findFirst sliceBinds null candidates;
    # systemd resets `SocketBindDeny` and `BPFProgram` at an empty value, so
    # only the entries after the last "" count. bitcoinix doesn't follow
    # escapes, line continuations and line breaks, so an entry with one counts
    # wherever it is. For simplicity, it refuses each deny entry, also one for
    # another address family, protocol or port, or one that a
    # `SocketBindAllow` entry covers. It accepts only the BPF hooks that never
    # run when systemd creates, configures, binds or listens on the socket.
    sliceConfigBlocksBind = sc: let
      denies = toList (sc.SocketBindDeny or []);
      programs = toList (sc.BPFProgram or []);
      plain = value: isString value && !any (char: hasInfix char value) [ "\\" "\n" "\r" ];
      afterReset = foldl' (kept: value: if value == "" then [] else kept ++ [ value ]) [];
      # The attach types in systemd's `bpf_cgroup_attach_type_table` that don't
      # run for the socket's creation, options, bind and listen. Other and
      # unknown types count as a bind policy.
      harmlessHooks = [ "ingress" "egress" "connect4" "connect6" "sendmsg4" "sendmsg6"
        "recvmsg4" "recvmsg6" "sysctl" "device" ];
      isHarmless = program: let type = builtins.match "([a-z0-9_]+):.+" program; in
        type != null && elem (head type) harmlessHooks;
    in !all plain (denies ++ programs) || afterReset denies != []
      || !all isHarmless (afterReset programs);
    sliceBlocksBind = unitName: any sliceConfigBlocksBind (slicesByName.${unitName} or []);
    bindPolicy = findFirst sliceBlocksBind null candidates;
  in
    if slice != null && !isValidSlice then {
      ok = false;
      invalidSlice = value;
    } else if bound != null then {
      ok = false;
      boundSlice = bound;
    } else if bindPolicy != null then {
      ok = false;
      bindPolicySlice = bindPolicy;
    } else {
      ok = true;
    };

  # The settings of a daemon's unit that apply to its own listening sockets.
  # systemd creates a socket unit's listener in that unit's cgroup, so a socket
  # unit that holds the daemon's port takes them over. It takes only the IP
  # filters of the BPF programs, because other hooks and `SocketBindDeny` would
  # restrict the socket's own bind. It takes `NFTSet` as it is, because systemd
  # adds a socket unit to a set only for the cgroup source.
  listenerSettings = serviceConfig: let
    # `listenerSettingsArePlain` refuses a program that isn't a string
    bpfPrograms = filter (program: isString program && (hasPrefix "ingress:" program || hasPrefix "egress:" program))
      (toList (serviceConfig.BPFProgram or []));
  in filterAttrs (key: _: elem key [
    "Slice" "IPAddressAllow" "IPAddressDeny" "IPIngressFilterPath" "IPEgressFilterPath"
    "RestrictNetworkInterfaces" "NFTSet"
  ]) serviceConfig
  // optionalAttrs (bpfPrograms != []) {
    BPFProgram = bpfPrograms;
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
