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
        Peers (`host:port`) to connect to exclusively. When set, rbitcoin makes
        no other outbound connections.
      '';
    };
    dataDir = mkOption {
      type = types.path;
      default = "/var/lib/rbitcoin";
      description = "The data directory for rbitcoin.";
    };
    coldDataDir = mkOption {
      type = with types; nullOr path;
      default = null;
      description = ''
        Optional second data directory for the large, rarely read witness
        archive (several hundred GiB on mainnet), so it can live on slower
        storage.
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
          Whether to serve the Bitcoin Core compatible JSON-RPC subset over TCP.
          Clients authenticate with an RPC cookie at `cookieFile`, readable by
          group `rbitcoinrpc`. The cookie appears there only once rbitcoin
          listens on the RPC port. Until rbitcoin has built its address index
          (and always without `shIndex`), it opens the port as it starts,
          before it syncs. Once the index exists, a restarted rbitcoin opens
          the port, and the unix socket, only after it has caught up with the
          chain. The unix socket in `dataDir` is always enabled for the
          `rbitcoin-cli` wrapper.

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
          that keeps the cookie, like mempool, must not outlive the
          publication: give its unit `BindsTo` (without `After`) and
          `WantedBy` on `rbitcoin-rpc-cookie.service`, which exits when it
          removes the cookie and starts again to wait for the next one.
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
    cli = mkOption {
      readOnly = true;
      type = types.package;
      # As the service user when root runs it: rbitcoin owns dataDir and
      # could replace rpc.sock with a link to a socket that only root reaches
      default = pkgs.writers.writeBashBin "rbitcoin-cli" ''
        exec ${nbLib.runAsUserIfRoot cfg.user} ${cfg.package}/bin/rbitcoin-cli --network ${cfg.network} \
          --rpc-socket ${escapeShellArg "${dataDir}/rpc.sock"} "$@"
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

  torSocket = nbLib.addressWithPort nbLib.torClient.addr nbLib.torClient.port;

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
  # Listeners that must not share a socket with rbitcoin's (for setups without
  # netns isolation, where every service binds 127.0.0.1 by default).
  # A wildcard takes every address of its family, and the IPv6 wildcard
  # (dual-stack, as Linux binds it by default) the IPv4 ones too. Host names
  # (bitcoind's, with the bitcoind-remote preset) only match themselves.
  sameSocket = a: b: let
    x = bindTarget a.address;
    y = bindTarget b.address;
  in a.port == b.port && (
    if !(nbLib.isIPAddress a.address && nbLib.isIPAddress b.address) then a.address == b.address
    else (!x.ipv4 && x.wildcard) || (!y.ipv4 && y.wildcard)
      || (x.ipv4 == y.ipv4 && (x.value == y.value || x.wildcard || y.wildcard)));
  collision = name: mine: other: otherName: {
    assertion = !(sameSocket mine other);
    message = ''
      services.rbitcoin.${name} (${listenAddress mine.address mine.port}) collides
      with ${otherName} (${listenAddress other.address other.port}). Set a different port.
    '';
  };
  inherit (config.services) bitcoind electrs fulcrum rtl;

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
  pendingCookie = "/run/rbitcoin-rpc.pending";

  # The listeners that take a client's connection to a TCP address of
  # rbitcoin's: that address and the wildcards. `ss` prints IPv6 addresses in
  # brackets, in the spelling of `nbLib.canonicalIPAddress`, and a dual-stack
  # wildcard as `*`. A connection to an IPv4-mapped address goes to the IPv4
  # address.
  portListeners = address: port: let
    canonical = nbLib.canonicalIPAddress (nbLib.address address);
    clientAddress = if hasPrefix "::ffff:" canonical && hasInfix "." canonical
      then removePrefix "::ffff:" canonical
      else canonical;
    p = toString port;
  in [ "${listenAddress clientAddress port}" "[::]:${p}" "*:${p}" ]
    ++ optionals (!hasInfix ":" clientAddress) [
      "0.0.0.0:${p}"
      "[::ffff:${clientAddress}]:${p}"
    ];
  rpcListeners = portListeners cfg.rpc.address cfg.rpc.port;

  # A script that exits 0 if the process with pid $1 owns all of
  # `portListeners address port`, and there is at least one. Sockets are
  # matched by inode against the process's open files. Process names are not
  # used: `ss -p` prints them unescaped, and any user can name a process
  # `pid=<pid>,`.
  portOwnedBy = name: address: port: pkgs.writers.writeBash "rbitcoin-${name}-port-owned-by" ''
    set -euo pipefail
    pid=$1
    [[ $pid =~ ^[1-9][0-9]*$ ]] || exit 1
    # The inodes of the process's open sockets, in one pass: rbitcoin keeps
    # thousands of files open.
    # `find` exits 1 when an fd closes between listing the directory and
    # reading the link, which happens all the time. Its status is ignored: a
    # skipped fd can only drop an inode from the list, and a listener whose
    # inode is not in the list counts as another owner below, so the check
    # still fails closed. rbitcoin's own listener fds stay open.
    inodes=" $({ ${pkgs.findutils}/bin/find /proc/"$pid"/fd -mindepth 1 -printf '%l\n' 2>/dev/null || true; } \
      | ${pkgs.gnused}/bin/sed -n 's/^socket:\[\([0-9]*\)\]$/\1/p' | ${pkgs.coreutils}/bin/tr '\n' ' ') "
    # Only the first `ino:` field: later fields like `cgroup:` hold names
    # that users choose
    ${pkgs.iproute2}/bin/ss -Hltne 'sport = :${toString port}' \
      | ${pkgs.gawk}/bin/awk -v mine="$inodes" -v listeners='${concatStringsSep " " (portListeners address port)}' '
          BEGIN { n = split(listeners, l, " "); for (i = 1; i <= n; i++) relevant[l[i]] = 1 }
          !($4 in relevant) { next }
          {
            found = 1; ino = ""
            for (i = 5; i <= NF; i++) if ($i ~ /^ino:/) { ino = substr($i, 5); break }
            if (ino == "" || index(mine, " " ino " ") == 0) other = 1
          }
          END { exit !(found && !other) }'
  '';
  rpcPortOwnedBy = portOwnedBy "rpc" cfg.rpc.address cfg.rpc.port;

  publishCookie = nbLib.script "rbitcoin-rpc-cookie-publish" ''
    pid=$(${config.systemd.package}/bin/systemctl show -P MainPID rbitcoin.service)
    if [[ ! $pid =~ ^[1-9][0-9]*$ ]]; then
      echo "rbitcoin has no main process"
      exit 1
    fi
    owned() { ${rpcPortOwnedBy} "$pid"; }
    if ! owned; then
      echo "Waiting for rbitcoin to listen on ${concatStringsSep ", " rpcListeners}"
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
  # An absolute path without empty, `.` and `..` components, so that equal
  # directories compare equal. Only the text: links are not resolved.
  normalizePath = path: "/" + concatStringsSep "/" (foldl (parts: part:
    if part == "" || part == "." then parts
    else if part == ".." then (if parts == [] then [] else init parts)
    else parts ++ [ part ]) [] (splitString "/" (toString path)));
  dataDir = normalizePath cfg.dataDir;
  coldDataDir = mapNullable normalizePath cfg.coldDataDir;
  dataDirs = [ dataDir ] ++ optional (coldDataDir != null) coldDataDir;
  isUnder = dir: path: path == dir || hasPrefix "${dir}/" path;
  # A path in a unit's dependency and sandboxing settings, which split
  # unquoted values at spaces and expand `%` specifiers
  unitPath = path: ''"${replaceStrings [ "\\" "\"" "%" ] [ "\\\\" "\\\"" "%%" ] path}"'';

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
  # Always serve the unix socket, used by `cfg.cli`. Naming its path makes
  # rbitcoin create it with mode 0660, so group `cfg.group` (the operator)
  # can connect.
  ++ [ "--rpc" "--rpc-socket=${dataDir}/rpc.sock" ]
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
      { assertion = all (dir: dir != "/") dataDirs;
        message = ''
          services.rbitcoin.dataDir and coldDataDir must not be `/`: rbitcoin takes
          ownership of its data directories.
        '';
      }
      { assertion = let bitcoindDir = normalizePath bitcoind.dataDir; in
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
    ]
    ++ optionals bitcoind.enable (
      optional cfg.rpc.enable
        (collision "rpc.port" cfg.rpc bitcoind.rpc "services.bitcoind.rpc.port")
      ++ optional (cfg.listen && bitcoind.listen)
      (collision "port" cfg bitcoind "services.bitcoind.port"))
    ++ optional (cfg.electrum.enable && electrs.enable)
      (collision "electrum.port" cfg.electrum electrs "services.electrs.port")
    ++ optional (cfg.electrum.enable && fulcrum.enable)
      (collision "electrum.port" cfg.electrum fulcrum "services.fulcrum.port")
    ++ optional (cfg.esplora.enable && rtl.enable)
      (collision "esplora.port" cfg.esplora rtl "services.rtl.port")
    ++ optional (cfg.esplora.enable && cfg.electrum.enable)
      (collision "esplora.port" cfg.esplora cfg.electrum "services.rbitcoin.electrum.port")
    ++ optional (cfg.esplora.enable && cfg.rpc.enable)
      (collision "esplora.port" cfg.esplora cfg.rpc "services.rbitcoin.rpc.port");

    environment.systemPackages = [ cfg.package (hiPrio cfg.cli) ];

    systemd.tmpfiles.rules = [
      "d '${dataDir}' 0750 ${cfg.user} ${cfg.group} - -"
    ] ++ optional (coldDataDir != null)
      "d '${coldDataDir}' 0750 ${cfg.user} ${cfg.group} - -";

    systemd.services.rbitcoin = {
      description = "rbitcoin Bitcoin full node";
      wantedBy = [ "multi-user.target" ];
      # A local bitcoind is the usual `connect` peer
      after = [ "network.target" ] ++ optional bitcoind.enable "bitcoind.service";
      unitConfig.RequiresMountsFor = map unitPath dataDirs;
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
        ReadWritePaths = map unitPath dataDirs;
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
    nix-bitcoin.operator.groups = [ cfg.group ];
  };
}
