{ config, lib, pkgs, utils, ... }:

with lib;
let
  options.services.rbitcoin = {
    enable = mkEnableOption ''
      rbitcoin, an experimental Bitcoin full node in Rust with built-in
      Electrum and Esplora servers.
      rbitcoin keeps its own archive format and cannot share a data directory
      with bitcoind'';
    package = mkOption {
      type = types.package;
      default = config.nix-bitcoin.pkgs.rbitcoin;
      defaultText = "config.nix-bitcoin.pkgs.rbitcoin";
      description = "The rbitcoin package to use.";
    };
    network = mkOption {
      type = types.enum (attrNames defaultPorts);
      default = config.services.bitcoind.network;
      defaultText = "config.services.bitcoind.network";
      description = ''
        The network to sync. Defaults to the deployment's network,
        {option}`services.bitcoind.network`. `testnet` is testnet3.
      '';
    };
    address = mkOption {
      type = nbLib.types.ipAddress;
      default = "127.0.0.1";
      description = "Address to listen for peer connections.";
    };
    port = mkOption {
      type = nbLib.types.nonZeroPort;
      default = defaultPorts.${cfg.network}.p2p;
      defaultText = "8333 for mainnet, the network's default port otherwise";
      description = "Port to listen for peer connections.";
    };
    listen = mkOption {
      type = types.bool;
      default = true;
      description = "Whether to accept incoming peer connections.";
    };
    connect = mkOption {
      type = with nbLib.types; listOf hostWithPort;
      default = [ ];
      example = [ "127.0.0.1:18444" ];
      description = ''
        When nonempty, restrict regular outbound peer connections to these
        peers (`host:port`) once caught up. During catch-up, rbitcoin may fill
        unused connection slots with peers from its address book. With
        `tor.proxy`, rbitcoin can still broadcast locally submitted transactions
        to up to two other peers from its address book. Incoming connections
        are controlled by `listen`.
      '';
    };
    dataDir = mkOption {
      type = types.path;
      default = if cfg.network == "mainnet" then "/var/lib/rbitcoin"
        else "/var/lib/rbitcoin-${cfg.network}";
      defaultText = ''"/var/lib/rbitcoin" on mainnet, "/var/lib/rbitcoin-<network>" otherwise'';
      description = ''
        The data directory for rbitcoin. The default keeps one store per
        network: `/var/lib/rbitcoin` on mainnet, `/var/lib/rbitcoin-<network>`
        otherwise. A store belongs to the network that first opened it and
        refuses to open on another.
      '';
    };
    coldDataDir = mkOption {
      type = with types; nullOr path;
      default = null;
      description = ''
        Optional second data directory for the large, rarely read witness
        archive (several hundred GiB on mainnet), so it can live on slower
        storage. It belongs to the store in `dataDir`, so do not share it
        between networks. rbitcoin does not move existing files there:
        enabling this on a node that already has an archive requires
        stopping rbitcoin and moving the files first, or the start fails.
        See docs/service/rbitcoin.md for the procedure.
      '';
    };
    milestone = mkOption {
      type = with types; nullOr ints.u32;
      default = null;
      description = ''
        Height below which script validation is skipped (comparable to
        bitcoind's `assumevalid`). `null` keeps rbitcoin's anchored default.
        `0` validates every script. Changing this after the initial sync
        requires a new data directory.
      '';
    };
    shIndex = mkOption {
      type = types.bool;
      default = cfg.electrum.enable;
      defaultText = "config.services.rbitcoin.electrum.enable";
      description = ''
        Whether to build the scripthash (address) index, which the Electrum
        and Esplora address methods require. It is built once the node
        reaches the tip; on mainnet this takes several hours.
      '';
    };
    maxShCreates = mkOption {
      type = types.ints.u32;
      default = 10000;
      description = ''
        Refuse unpaged address-history and balance queries for scripts with
        more than this many outputs. Each such query loads every output, so
        the cap bounds the cost of a single unauthenticated Electrum request.
        `0` means no cap.
      '';
    };
    rpc = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Whether to serve the Bitcoin Core compatible JSON-RPC subset over TCP,
          for clients that can't use the unix socket `rpcSocket`, which is
          always enabled and which local clients should use instead (see
          `cookieFile`). Clients authenticate with an RPC cookie at
          `cookieFile`, readable by group `rbitcoinrpc`. The cookie appears
          there only once rbitcoin listens on the RPC port. Until rbitcoin has
          built its address index (and always without `shIndex`), it opens
          the port as it starts, before it syncs. Once the index exists, a
          restarted rbitcoin opens the port, and the unix socket, only after
          it has caught up with the chain.

          WARNING: The cookie is an administrative credential. rbitcoin has
          no restricted or read-only credential, so every method (including
          `stop` and `invalidateblock`) is available to anyone who can read
          it. Do not add services you do not trust to group `rbitcoinrpc`.
        '';
      };
      address = mkOption {
        type = nbLib.types.ipAddress;
        default = "127.0.0.1";
        description = "Address to listen for JSON-RPC connections.";
      };
      port = mkOption {
        type = nbLib.types.nonZeroPort;
        default = defaultPorts.${cfg.network}.rpc;
        defaultText = "8332 for mainnet, the network's default port otherwise";
        description = "Port to listen for JSON-RPC connections.";
      };
      portOwnedBy = mkOption {
        internal = true;
        readOnly = true;
        default = rpcPortOwnedBy;
        description = ''
          Script that exits 0 if the process with the given pid owns the RPC
          port. Used by `rbitcoin-rpc-cookie` and the tests.
        '';
      };
      cookieFile = mkOption {
        readOnly = true;
        type = types.path;
        default = "/run/rbitcoin-rpc/rpc.cookie";
        description = ''
          Bitcoin Core format RPC cookie, regenerated on every start. It exists
          only while rbitcoin holds its RPC port, so a client that finds it
          talks to rbitcoin and not to another local process that took the
          port before rbitcoin opened it (after a restart, rbitcoin opens it
          only once it has caught up). Clients wait for it in their start
          script, not in a start job, which would block for as long. A client
          that keeps the cookie must not outlive the publication: give its
          unit `BindsTo` (without `After`) and `WantedBy` on
          `rbitcoin-rpc-cookie.service`, which exits when it removes the
          cookie and starts again to wait for the next one.

          The publisher checks every 5 seconds that rbitcoin still holds the
          port. If rbitcoin closes its listener while it keeps running, a
          client that keeps the cookie can send it to the port until the
          check notices, and without netns isolation another local user can
          be listening there by then. Local clients that can use a unix socket
          should use `rpcSocket`, which no other user can take over.
        '';
      };
    };
    electrum = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Whether to serve the Electrum protocol (plain TCP). The listener only
          opens once the scripthash index has caught up with the tip.
        '';
      };
      address = mkOption {
        type = nbLib.types.ipAddress;
        default = "127.0.0.1";
        description = "Address to listen for Electrum connections.";
      };
      port = mkOption {
        type = nbLib.types.nonZeroPort;
        default = 50001;
        description = "Port to listen for Electrum connections.";
      };
      portOwnedBy = mkOption {
        internal = true;
        readOnly = true;
        default = portOwnedBy "electrum" cfg.electrum.address cfg.electrum.port;
        description = ''
          Script that exits 0 if the process with the given pid owns the
          Electrum port. Used by `rbitcoin-space-servers`.
        '';
      };
    };
    esplora = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Whether to serve the Esplora REST API over TCP (unauthenticated, like
          Electrum). Address and scripthash routes need
          {option}`services.rbitcoin.shIndex`. The listener opens only after
          rbitcoin has caught up, and with `shIndex` only once the scripthash
          index has reached the tip.
        '';
      };
      address = mkOption {
        type = nbLib.types.ipAddress;
        default = "127.0.0.1";
        description = "Address to listen for Esplora connections.";
      };
      port = mkOption {
        type = nbLib.types.nonZeroPort;
        # rbitcoin's default, 3000, is RTL's default port
        default = 3002;
        description = "Port to listen for Esplora connections.";
      };
      portOwnedBy = mkOption {
        internal = true;
        readOnly = true;
        default = portOwnedBy "esplora" cfg.esplora.address cfg.esplora.port;
        description = ''
          Script that exits 0 if the process with the given pid owns the
          Esplora port. Used by `rbitcoin-space-servers`.
        '';
      };
    };
    logLevel = mkOption {
      type = types.enum [ "trace" "debug" "info" "warn" "error" ];
      default = "info";
      description = "Log level.";
    };
    extraArgs = mkOption {
      type = with types; listOf str;
      default = [ ];
      description = "Extra command line arguments passed to rbitcoin-node.";
    };
    user = mkOption {
      type = types.str;
      default = "rbitcoin";
      description = "The user as which to run rbitcoin.";
    };
    group = mkOption {
      type = types.str;
      default = cfg.user;
      description = "The group as which to run rbitcoin.";
    };
    rpcSocket = mkOption {
      readOnly = true;
      type = types.path;
      default = "${socketDir}/rpc.sock";
      description = ''
        rbitcoin's JSON-RPC unix socket, always enabled. It serves every
        method, without a credential, to group `rbitcoinrpc` (like the RPC
        cookie): the operator and mempool. Only rbitcoin can create the
        socket in its directory, so unlike a client of the TCP port, a client
        of the socket can't reach another local user's listener. rbitcoin
        opens it together with RPC, which once it has an address index is
        only after it has caught up with the chain (see `rpc.enable`).
      '';
    };
    cli = mkOption {
      readOnly = true;
      type = types.package;
      # As the service user when root runs it: rbitcoin owns the socket's
      # directory and could replace rpc.sock with a link to a socket that only
      # root reaches
      default = pkgs.writers.writeBashBin "rbitcoin-cli" ''
        exec ${nbLib.runAsUserIfRoot cfg.user} ${cfg.package}/bin/rbitcoin-cli --network ${cfg.network} \
          --rpc-socket ${escapeShellArg cfg.rpcSocket} "$@"
      '';
      defaultText = "(See source)";
      description = "Binary to connect with the rbitcoin instance.";
    };
    inherit (nbLib) tor;
  };

  cfg = config.services.rbitcoin;
  nbLib = config.nix-bitcoin.lib;

  # The networks this module supports, which include every network of
  # `services.bitcoind.network`
  defaultPorts = {
    mainnet = { p2p = 8333; rpc = 8332; };
    testnet = { p2p = 18333; rpc = 18332; };
    testnet4 = { p2p = 48333; rpc = 48332; };
    signet = { p2p = 38333; rpc = 38332; };
    regtest = { p2p = 18444; rpc = 18443; };
  };

  # A bind address keeps a wildcard, unlike `nbLib.addressWithPort`
  listenAddress = nbLib.bindAddressWithPort;

  # The endpoint every Tor client uses. It fails evaluation without Tor's
  # client (`requireTorClient`), so `tor.proxy` needs it.
  torSocket = config.nix-bitcoin.torClientAddressWithPort;
  # The socket unit that holds Tor's SOCKS port, if any. rbitcoin binds to it,
  # so it stops when the port is released and never dials a port that another
  # local user could take.
  torSocksUnits = optionals cfg.tor.proxy config.nix-bitcoin.torSocksUnits;

  # An IP address as a bind compares it: its family and value, whatever its
  # spelling. An IPv4-mapped IPv6 address binds the IPv4 address.
  bindTarget = address: let
    bits = nbLib.ipAddressBits address;
    mapped = hasInfix ":" address && hasPrefix (fixedWidthString 80 "0" "" + fixedWidthString 16 "1" "") bits;
    ipv4 = !hasInfix ":" address || mapped;
    value = if mapped then substring 96 32 bits else bits;
  in {
    inherit ipv4 value;
    wildcard = !hasInfix "1" value;
  };
  inherit (config.services) bitcoind electrs fulcrum rtl;

  # The TCP listeners of rbitcoin and of the services whose default ports are
  # rbitcoin's (Core's), or whose default address is, like rbitcoin's,
  # 127.0.0.1. Each is compared with every other, whatever its protocol.
  # Listeners in different network namespaces (with netns-isolation, each
  # service has its own) never collide.
  netnsOf = unit: config.systemd.services.${unit}.serviceConfig.NetworkNamespacePath or null;
  # An IPv6 wildcard takes the IPv4 addresses too, unless the namespace's
  # `net.ipv6.bindv6only` is set. The sysctl is per namespace and 0 in a new
  # one; `boot.kernel.sysctl` sets the host's.
  hostBindv6only = toString (config.boot.kernel.sysctl."net.ipv6.bindv6only" or "") == "1";
  listener = unit: option: address: port: let
    netns = netnsOf unit;
  in {
    inherit option address port netns;
    dualStack = netns != null || !hostBindv6only;
  };
  rbitcoinListeners = map (l: listener "rbitcoin" "services.rbitcoin.${l.name}" l.address l.port) (
    optional cfg.listen { name = "port"; inherit (cfg) address port; }
    ++ optional cfg.rpc.enable { name = "rpc.port"; inherit (cfg.rpc) address port; }
    ++ optional cfg.electrum.enable { name = "electrum.port"; inherit (cfg.electrum) address port; }
    ++ optional cfg.esplora.enable { name = "esplora.port"; inherit (cfg.esplora) address port; });
  # The bitcoind-remote preset keeps bitcoind enabled with the remote node's
  # addresses, and replaces the daemon with a oneshot unit. Those addresses
  # are no local listeners.
  localBitcoind = bitcoind.enable && (config.systemd.services.bitcoind.serviceConfig.Type or null) == "notify";
  # `tcp://<host>:<port>`, where ZMQ takes `*` for every IPv4 address
  zmqListener = option: endpoint: let
    m = builtins.match "tcp://(\\[([^]]+)]|([^:]+)):([0-9]+)" endpoint;
    host = if elemAt m 1 != null then elemAt m 1 else elemAt m 2;
  in optional (endpoint != null && m != null)
    (listener "bitcoind" option (if host == "*" then "0.0.0.0" else host) (toInt (elemAt m 3)));
  otherListeners = optionals localBitcoind (
      optional bitcoind.listen (listener "bitcoind" "services.bitcoind.port" bitcoind.address bitcoind.port)
      ++ optional (bitcoind.listen && bitcoind.onionPort != null)
        (listener "bitcoind" "services.bitcoind.onionPort" bitcoind.address bitcoind.onionPort)
      ++ optional bitcoind.listenWhitelisted
        (listener "bitcoind" "services.bitcoind.whitelistedPort" bitcoind.address bitcoind.whitelistedPort)
      ++ [ (listener "bitcoind" "services.bitcoind.rpc.port" bitcoind.rpc.address bitcoind.rpc.port) ]
      ++ zmqListener "services.bitcoind.zmqpubrawblock" bitcoind.zmqpubrawblock
      ++ zmqListener "services.bitcoind.zmqpubrawtx" bitcoind.zmqpubrawtx)
    ++ optionals electrs.enable [
      (listener "electrs" "services.electrs.port" electrs.address electrs.port)
      (listener "electrs" "services.electrs.monitoringPort" electrs.address electrs.monitoringPort)
    ]
    ++ optional fulcrum.enable (listener "fulcrum" "services.fulcrum.port" fulcrum.address fulcrum.port)
    ++ optional rtl.enable (listener "rtl" "services.rtl.port" rtl.address rtl.port);

  # The addresses of each family that a listener takes: null, "any", "one"
  # or `bindTarget`'s value.
  # Only a ZMQ endpoint has a name instead of an IP address. Core turns on
  # ZMQ's IPv6 only for a numeric IPv6 address (`IsZMQAddressIPV6`), so ZMQ
  # binds a name to one IPv4 address: an interface's first one (`lo` is
  # 127.0.0.1), else what the name resolves to (`localhost` is 127.0.0.1).
  # Which one isn't known at evaluation for other names, so they are "one":
  # an address that only a wildcard surely takes.
  takes = l: if nbLib.isIPAddress l.address then let
    t = bindTarget l.address;
    value = if t.wildcard then "any" else t.value;
  in if t.ipv4 then { v4 = value; v6 = null; }
    else { v4 = if t.wildcard && l.dualStack then "any" else null; v6 = value; }
  else if l.address == "lo" || toLower l.address == "localhost" then takes (l // { address = "127.0.0.1"; })
  else { v4 = "one"; v6 = null; };
  overlap = a: b: a != null && b != null && (a == "any" || b == "any" || (a == b && a != "one"));
  sameSocket = a: b: a.port == b.port && a.netns == b.netns
    && (let x = takes a; y = takes b; in overlap x.v4 y.v4 || overlap x.v6 y.v6);
  collision = mine: other: {
    assertion = !(sameSocket mine other);
    message = ''
      ${mine.option} (${listenAddress mine.address mine.port}) collides
      with ${other.option} (${listenAddress other.address other.port}). Set a different port.
    '';
  };
  # Each of rbitcoin's listeners against its later ones and the others'
  collisions = concatLists (imap0 (i: mine:
    map (collision mine) (drop (i + 1) rbitcoinListeners ++ otherListeners)) rbitcoinListeners);

  # With a proxy, rbitcoin dials every peer through it, local ones too
  # (`Dialer::connect` in rbitcoin-net's socks.rs). Tor refuses streams to
  # the addresses and names below (`ClientRejectInternalAddresses`, on by
  # default; `tor_addr_is_internal` and `tor_addr_hostname_is_local`), and an
  # exit's policy refuses them as well.
  torRefuses = peer: let
    host = removePrefix "[" (removeSuffix "]" (head (builtins.match "(\\[[^]]+]|[^:]+):[0-9]+" peer)));
    target = bindTarget host;
    inPrefix = prefix: let
      parts = splitString "/" prefix;
      net = nbLib.ipAddressBits (head parts);
    in hasPrefix (substring 0 (toInt (last parts)) net) target.value;
  in if !nbLib.isIPAddress host then
      elem (toLower host) [ "localhost" "local" ] || hasSuffix ".local" (toLower host)
    else any inPrefix (if target.ipv4 then [
      "0.0.0.0/8" "10.0.0.0/8" "127.0.0.0/8" "100.64.0.0/10"
      "169.254.0.0/16" "172.16.0.0/12" "192.168.0.0/16"
    ] else [ "::/127" "fc00::/7" "fe80::/10" "fec0::/10" ]);

  # rbitcoin reads its RPC cookie when it opens the RPC port. Once it has an
  # address index, a restarted rbitcoin opens the port only after catch-up,
  # which can be hours or days after the start (run.rs, `start_rpc_listener`
  # after `main_catch_up_peerless` in 0.10.0). Until then any local user can
  # listen on that port, so a client must not send the cookie before rbitcoin
  # holds it. rbitcoin's copy is in its 0700 runtime directory. root keeps a second
  # copy (`pendingCookie`), and `rbitcoin-rpc-cookie` publishes it at
  # `cfg.rpc.cookieFile` while rbitcoin's main process owns the RPC port.
  nodeCookie = "/run/rbitcoin/rpc.cookie";
  socketDir = "/run/rbitcoin-rpc-socket";
  pendingCookie = "/run/rbitcoin-rpc.pending";

  # The address a client connects to for a TCP listener of rbitcoin's, in the
  # spelling `ss` prints (`nbLib.canonicalIPAddress`), and its family. A
  # connection to an IPv4-mapped address goes to the IPv4 address.
  clientTarget = address: let
    canonical = nbLib.canonicalIPAddress (nbLib.address address);
    mapped = hasPrefix "::ffff:" canonical && hasInfix "." canonical;
    destination = if mapped then removePrefix "::ffff:" canonical else canonical;
  in {
    inherit destination;
    family = if hasInfix ":" destination then "6" else "4";
  };
  rpcTarget = clientTarget cfg.rpc.address;

  # An awk program for `ss -Hltne` lines that exits 0 if every listener that
  # could take a client's connection to `target` has an inode in the
  # variable `mine` (space-separated, with a space before and after each),
  # and there is at least one. A listener can take the connection unless its
  # address provably can't: another address of the destination's family, or
  # the other family. `ss` prints IPv6 addresses in brackets, a dual-stack
  # IPv6 wildcard as `*` and an IPv6-only one (IPV6_V6ONLY, or
  # net.ipv6.bindv6only) as `[::]`, and the IPv4 address that an IPv6 socket
  # binds as `[::ffff:<IPv4>]`. A listener bound to a device
  # (`<address>%<device>`) counts, whatever its address.
  # Only the first `ino:` field: later fields like `cgroup:` hold names that
  # users choose.
  ownsListeners = target: ''
    function takes(local,   host) {
      host = local
      sub(/:[0-9]+$/, "", host)
      if (host == "*" || host ~ /%/) return 1
      if (host ~ /^\[::ffff:[0-9.]+\]$/) host = substr(host, 9, length(host) - 9)
      if (host ~ /^\[/) return ${if target.family == "6" then ''host == "[::]" || host == "[${target.destination}]"'' else "0"}
      return ${if target.family == "4" then ''host == "0.0.0.0" || host == "${target.destination}"'' else "0"}
    }
    !takes($4) { next }
    {
      found = 1; ino = ""
      for (i = 5; i <= NF; i++) if ($i ~ /^ino:/) { ino = substr($i, 5); break }
      if (ino == "" || index(mine, " " ino " ") == 0) other = 1
    }
    END { exit !(found && !other) }
  '';

  # A script that exits 0 if the process with pid $1 owns every listener on
  # `port` that could take a client's connection to `address`
  # (`ownsListeners`), and there is at least one. Sockets are matched by
  # inode against the process's open files. Process names are not used:
  # `ss -p` prints them unescaped, and any user can name a process
  # `pid=<pid>,`.
  # The script carries its `target` and awk `program` so that tests can read
  # them without building it, which needs a builder for the evaluated system.
  portOwnedBy = name: address: port: let
    target = clientTarget address;
    program = ownsListeners target;
  in extendDerivation true { inherit target program; } (pkgs.writers.writeBash "rbitcoin-${name}-port-owned-by" ''
    set -euo pipefail
    pid=$1
    [[ $pid =~ ^[1-9][0-9]*$ ]] || exit 1
    # The inodes of the process's open sockets, in one pass: rbitcoin keeps
    # thousands of files open.
    # `find` exits 1 when an fd closes between listing the directory and
    # reading the link, which happens all the time. Its status is ignored: a
    # skipped fd can only drop an inode from the list, and a listener whose
    # inode is not in the list counts as another owner, so the check still
    # fails closed. rbitcoin's own listener fds stay open.
    inodes=" $({ ${pkgs.findutils}/bin/find /proc/"$pid"/fd -mindepth 1 -printf '%l\n' 2>/dev/null || true; } \
      | ${pkgs.gnused}/bin/sed -n 's/^socket:\[\([0-9]*\)\]$/\1/p' | ${pkgs.coreutils}/bin/tr '\n' ' ') "
    ${pkgs.iproute2}/bin/ss -Hltne 'sport = :${toString port}' \
      | ${pkgs.gawk}/bin/awk -v mine="$inodes" ${escapeShellArg program}
  '');
  rpcPortOwnedBy = portOwnedBy "rpc" cfg.rpc.address cfg.rpc.port;

  publishCookie = nbLib.script "rbitcoin-rpc-cookie-publish" ''
    pid=$(${config.systemd.package}/bin/systemctl show -P MainPID rbitcoin.service)
    if [[ ! $pid =~ ^[1-9][0-9]*$ ]]; then
      echo "rbitcoin has no main process"
      exit 1
    fi
    owned() { ${rpcPortOwnedBy} "$pid"; }
    if ! owned; then
      echo "Waiting for rbitcoin to listen on ${listenAddress rpcTarget.destination cfg.rpc.port}"
      until owned; do sleep 2; done
    fi
    install -m 0640 -g rbitcoinrpc '${pendingCookie}' '${cfg.rpc.cookieFile}.tmp'
    mv -fT '${cfg.rpc.cookieFile}.tmp' '${cfg.rpc.cookieFile}'
    echo "Published the RPC cookie at ${cfg.rpc.cookieFile}"
    # Keep watching: rbitcoin may restart between the check and the move, or
    # lose its listener while it keeps running. Exiting removes the runtime
    # directory and the cookie with it, stops the clients bound to this unit,
    # and the unit restarts and waits again.
    while owned; do sleep 5; done
    echo "rbitcoin no longer holds its RPC port, removing the cookie"
    rm -f '${cfg.rpc.cookieFile}'
    exit 1
  '';
  dataDir = nbLib.resolvePath cfg.dataDir;
  coldDataDir = mapNullable nbLib.resolvePath cfg.coldDataDir;
  dataDirs = [ dataDir ] ++ optional (coldDataDir != null) coldDataDir;
  isUnder = dir: path: path == dir || hasPrefix "${dir}/" path;
  unitDirs = map nbLib.unitPath dataDirs;

  args = [
    "--datadir=${dataDir}"
    "--network=${cfg.network}"
    "--log-level=${cfg.logLevel}"
  ]
  ++ (if cfg.listen
      then [ "--listen=${listenAddress cfg.address cfg.port}" ]
      else [ "--no-listen" ])
  ++ concatMap (peer: [ "--connect" peer ]) cfg.connect
  ++ optional (coldDataDir != null) "--datadir-cold=${coldDataDir}"
  ++ optional (cfg.milestone != null) "--milestone=${toString cfg.milestone}"
  ++ optionals cfg.shIndex [ "--sh-index" "--max-sh-creates=${toString cfg.maxShCreates}" ]
  # Always serve the unix socket, used by `cfg.cli` and mempool. Naming its
  # path makes rbitcoin create it with mode 0660. Its directory is setgid
  # `rbitcoinrpc` (see the tmpfiles rules), so that group can connect.
  ++ [ "--rpc" "--rpc-socket=${cfg.rpcSocket}" ]
  ++ optionals cfg.rpc.enable [
    "--rpc-listen=${listenAddress cfg.rpc.address cfg.rpc.port}"
    "--rpc-cookie-file=${nodeCookie}"
    # rbitcoin's own copy is 0600 (see ExecStartPre). Clients read the
    # published copy, see `nodeCookie`.
    "--rpc-cookie-perms" "owner"
  ]
  ++ optional cfg.electrum.enable "--electrum-listen=${listenAddress cfg.electrum.address cfg.electrum.port}"
  ++ optional cfg.esplora.enable "--esplora-listen=${listenAddress cfg.esplora.address cfg.esplora.port}"
  # Seed hostnames go to the proxy too; rbitcoin never resolves them locally
  # while a proxy is set.
  ++ optionals cfg.tor.proxy [
    "--proxy=${torSocket}"
    "--onion=${torSocket}"
  ]
  ++ cfg.extraArgs;
in {
  inherit options;

  config = mkIf cfg.enable {
    assertions = [
      { assertion = !cfg.electrum.enable || cfg.shIndex;
        message = "services.rbitcoin.electrum requires services.rbitcoin.shIndex.";
      }
      { assertion = all (dir: !(elem dir nbLib.sharedDirs)) dataDirs;
        message = ''
          services.rbitcoin.dataDir and coldDataDir must not be shared directories
          such as `/mnt`. Use dedicated subdirectories: rbitcoin takes ownership
          of them and restricts access to its user and group.
        '';
      }
      # rbitcoin compares the two paths as given and exits when they are equal
      # (`datadir-cold must differ from datadir`), so `/srv/cold/../rbitcoin`
      # would pass it and then fail on the same directory.
      { assertion = coldDataDir != dataDir;
        message = ''
          services.rbitcoin.coldDataDir must differ from services.rbitcoin.dataDir
          (both are ${dataDir}): the cold directory holds the archive split off the
          data directory.
        '';
      }
      { assertion = let bitcoindDir = nbLib.resolvePath bitcoind.dataDir; in
          all (dir: !(isUnder bitcoindDir dir || isUnder dir bitcoindDir)) dataDirs;
        message = ''
          services.rbitcoin.dataDir and coldDataDir must not contain, or be inside,
          services.bitcoind.dataDir: rbitcoin cannot read bitcoind's blocks.
        '';
      }
      { assertion = !cfg.tor.proxy || !any torRefuses cfg.connect;
        message = ''
          services.rbitcoin.connect has local or private peers (${concatStringsSep ", " (filter torRefuses cfg.connect)}),
          but services.rbitcoin.tor.proxy sends every connection through Tor, which
          refuses them. Set services.rbitcoin.tor.proxy = false (secure-node.nix enables it).
        '';
      }
    ] ++ collisions;

    environment.systemPackages = [ cfg.package (hiPrio cfg.cli) ];

    systemd.tmpfiles.rules = map (dir: "d ${dir} 0750 ${cfg.user} ${cfg.group} - -") unitDirs
      # The socket's directory. Only rbitcoin, its owner, can create or
      # replace the socket there, so a client of the socket reaches rbitcoin
      # and nobody else, unlike a client of a TCP port. setgid gives the
      # socket group `rbitcoinrpc`. Not a RuntimeDirectory: systemd resets
      # those to the service's group and RuntimeDirectoryMode before every
      # command it runs.
      ++ [ "d ${socketDir} 2750 ${cfg.user} rbitcoinrpc - -" ];

    systemd.services.rbitcoin = {
      description = "rbitcoin Bitcoin full node";
      wantedBy = [ "multi-user.target" ];
      # A local bitcoind is the usual `connect` peer
      after = [ "network.target" ] ++ optional bitcoind.enable "bitcoind.service" ++ torSocksUnits;
      bindsTo = torSocksUnits;
      unitConfig.RequiresMountsFor = unitDirs;
      serviceConfig = nbLib.defaultHardening // {
        # The cookie is written here instead of being a nix-bitcoin secret so
        # that it exists only at runtime and changes on every start. No
        # trailing newline, as Bitcoin Core writes it (clients send the
        # contents verbatim as HTTP Basic credentials). Runs as root (`+`) to
        # keep the copy that `rbitcoin-rpc-cookie` publishes, see `nodeCookie`.
        ExecStartPre = mkIf cfg.rpc.enable (nbLib.rootScript "rbitcoin-rpc-cookie" ''
          cookie='${nodeCookie}'
          # /run/rbitcoin belongs to the service user, who could swap a file
          # there for a symlink between root's write and its chown/chmod. Build
          # the cookie in a root-only directory and only rename it into place.
          dir=$(mktemp -d /run/rbitcoin-cookie.XXXXXX)
          trap 'rm -rf "$dir"' EXIT
          secret=$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')
          [[ ''${#secret} == 64 ]]
          printf '__cookie__:%s' "$secret" > "$dir/cookie"
          install -m 0600 "$dir/cookie" '${pendingCookie}'
          chown ${cfg.user}:${cfg.group} "$dir/cookie"
          chmod 0600 "$dir/cookie"
          mv -fT "$dir/cookie" "$cookie"
        '');
        ExecStart = "${cfg.package}/bin/rbitcoin-node ${utils.escapeSystemdExecArgs args}";
        User = cfg.user;
        Group = cfg.group;
        RuntimeDirectory = "rbitcoin";
        RuntimeDirectoryMode = "0700";
        Restart = "on-failure";
        RestartSec = "10s";
        # On shutdown the node flushes its tip tables and mempool.
        TimeoutStopSec = "15min";
        LimitNOFILE = 65536;
        ReadWritePaths = unitDirs ++ [ socketDir ];
        # The store sizes its caches from /proc/meminfo, which `ProcSubset=pid`
        # hides.
        ProcSubset = "all";
      } // nbLib.allowedIPAddresses cfg.tor.enforce;
    };

    systemd.services.rbitcoin-rpc-cookie = mkIf cfg.rpc.enable {
      description = "Publish rbitcoin's RPC cookie once rbitcoin holds its RPC port";
      # Starts with every start of rbitcoin and stops with it. Stopping
      # removes the runtime directory and with it the published cookie.
      wantedBy = [ "rbitcoin.service" ];
      bindsTo = [ "rbitcoin.service" ];
      partOf = [ "rbitcoin.service" ];
      after = [ "rbitcoin.service" ];
      serviceConfig = {
        # Waits without blocking a start job (for hours after a restart), and
        # runs for as long as the cookie is published. Clients that keep the
        # cookie bind to this unit (BindsTo, no After) and stop when it exits.
        Type = "exec";
        ExecStart = publishCookie;
        # root, to see which process holds the port. The group owns the
        # runtime directory.
        User = "root";
        Group = "rbitcoinrpc";
        RuntimeDirectory = "rbitcoin-rpc";
        RuntimeDirectoryMode = "0750";
        UMask = "0027";
        Restart = "on-failure";
        RestartSec = "5s";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        # rbitcoin's network namespace, with netns-isolation
        NetworkNamespacePath = config.systemd.services.rbitcoin.serviceConfig.NetworkNamespacePath or null;
      };
    };

    users.users.${cfg.user} = {
      isSystemUser = true;
      inherit (cfg) group;
    };
    users.groups.${cfg.group} = {};
    users.groups.rbitcoinrpc = {};
    # The group, for the data directories, and `rbitcoinrpc`, for `cfg.cli`
    nix-bitcoin.operator.groups = [ cfg.group "rbitcoinrpc" ];
  };
}
