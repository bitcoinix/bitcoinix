{ config, lib, pkgs, ... }:

with lib;
let
  options.services.rbitcoin-space = {
    enable = mkEnableOption ''
      rbitcoin.space, a block explorer for rbitcoin with a live mempool, blocks,
      mining pages and an Esplora-compatible API.
      It enables {option}`services.rbitcoin` with its Electrum and Esplora
      servers and the address index, and calls rbitcoin's JSON-RPC through
      its unix socket'';
    address = mkOption {
      type = nbLib.types.ipAddress;
      default = "127.0.0.1";
      description = "HTTP server address.";
    };
    port = mkOption {
      type = nbLib.types.nonZeroPort;
      default = 60847; # A random private port
      description = "HTTP server port.";
    };
    dataDir = mkOption {
      type = types.path;
      default = "/var/lib/rbitcoin-space";
      description = ''
        The explorer's SQLite store, one `<network>.sqlite` file per network.
        Use a dedicated directory outside the node's data directories.
        The backfill rebuilds only its block rows. The block audits, the
        mempool history and the replacement record are recorded as they
        happen and are lost for good with the file.
      '';
    };
    mempool = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Whether to follow the node's mempool, for the live mempool, projected
        blocks and fee recommendations. The tracker polls the node about once a
        second (about 150 MB a minute of RPC traffic on mainnet).
      '';
    };
    broadcast = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Whether `POST /api/tx` relays transactions to the node. It is the
        explorer's only write to the node.
      '';
    };
    settings = mkOption {
      type = with types; attrsOf (oneOf [ str int bool ]);
      default = { };
      example = {
        BACKFILL_BUSY_PERCENT = 25;
        CLIENT_RATE_PER_SEC = 40;
      };
      description = ''
        Further environment variables, documented in upstream's
        [CONFIG.md](https://github.com/smolcars/rbitcoin-space/blob/v${cfg.package.version}/docs/CONFIG.md).
        The node connection, listener and data directory are set by this module.
        These values are copied to the world-readable Nix store, so they must
        not hold secrets.

        Lightning gossip (`<NET>_LIGHTNING_ENABLED`) and the Ark pages
        (`<NET>_BARK_URL`, `<NET>_ARKADE_URL`) connect to the internet, so they
        fail with {option}`services.rbitcoin-space.tor.enforce`.
      '';
    };
    package = mkOption {
      type = types.package;
      default = config.nix-bitcoin.pkgs.rbitcoin-space;
      defaultText = "config.nix-bitcoin.pkgs.rbitcoin-space";
      description = "The package providing the explorer's server and frontend.";
    };
    user = mkOption {
      type = types.str;
      default = "rbitcoin-space";
      description = "The user as which to run rbitcoin.space.";
    };
    group = mkOption {
      type = types.str;
      default = cfg.user;
      description = "The group as which to run rbitcoin.space.";
    };
    tor.enforce = nbLib.tor.enforce;
  };

  cfg = config.services.rbitcoin-space;
  nbLib = config.nix-bitcoin.lib;
  rbitcoin = config.services.rbitcoin;
  dataDir = nbLib.resolvePath cfg.dataDir;
  nodeDirs = map nbLib.resolvePath (
    [ rbitcoin.dataDir config.services.bitcoind.dataDir ]
    ++ optional (rbitcoin.coldDataDir != null) rbitcoin.coldDataDir
  );

  # The explorer reads each network's settings under its own prefix.
  # rbitcoin's `testnet` is testnet3, which the explorer does not support.
  prefixes = {
    mainnet = "MAINNET";
    signet = "SIGNET";
    testnet4 = "TESTNET4";
    regtest = "REGTEST";
  };
  supported = prefixes ? ${rbitcoin.network};
  net = prefixes.${rbitcoin.network} or "UNSUPPORTED";

  # Set by the module, so `settings` must not override them
  managed = [ "LISTEN_ADDR" "DATA_DIR" "BROADCAST_ENABLED" ]
    ++ map (name: "${net}_${name}") [
      "RPC_HOST" "RPC_PORT" "RPC_USER" "RPC_PASSWORD"
      "ESPLORA_URL" "ELECTRUM_ADDR" "MEMPOOL_ENABLED"
    ];

  env = {
    LISTEN_ADDR = bracketed cfg.address cfg.port;
    DATA_DIR = dataDir;
    BROADCAST_ENABLED = cfg.broadcast;
    # The service runs under systemd, which adds its own timestamps
    LOG_FORMAT = "text";
    # rbitcoin's RPC socket, not its TCP port: only rbitcoin can create the
    # socket, while any local user can listen on the port when rbitcoin
    # doesn't, and the explorer would send that listener its requests.
    # `RPC_HOST` takes a socket path with
    # ../pkgs/rbitcoin-space/0001-rpc-unix-socket.patch, which sends no
    # credentials there. The explorer requires the other three; the socket
    # ignores them.
    "${net}_RPC_HOST" = rbitcoin.rpcSocket;
    "${net}_RPC_PORT" = rbitcoin.rpc.port;
    "${net}_RPC_USER" = "unused";
    "${net}_RPC_PASSWORD" = "unused";
    "${net}_ESPLORA_URL" = "http://${hostPort rbitcoin.esplora.address rbitcoin.esplora.port}";
    "${net}_ELECTRUM_ADDR" = hostPort rbitcoin.electrum.address rbitcoin.electrum.port;
    "${net}_MEMPOOL_ENABLED" = cfg.mempool;
  } // cfg.settings;

  # `bracketed` is for the explorer's own listener and keeps a wildcard
  # address. `hostPort` is for connecting to rbitcoin, so it maps a wildcard
  # listen address to loopback.
  bracketed = nbLib.bindAddressWithPort;
  hostPort = nbLib.addressWithPort;

  toEnv = v: if isBool v then boolToString v else toString v;

  # The unit that runs while rbitcoin holds the Esplora and Electrum ports
  watcher = "rbitcoin-space-servers.service";

  # rbitcoin opens Esplora and Electrum only once its address index reaches
  # the tip, on a fresh node days after RPC. Until then any local user can
  # listen on those ports, and the explorer would serve that listener's
  # blocks, transactions and address histories, and store its blocks.
  # `rbitcoin-space-servers` creates `serversOwned` while rbitcoin's main
  # process holds both ports, like `rbitcoin-rpc-cookie` publishes the RPC
  # cookie only while it holds the RPC port.
  serversDir = "/run/rbitcoin-space-servers";
  serversOwned = "${serversDir}/owned";
  servers = "Esplora (${hostPort rbitcoin.esplora.address rbitcoin.esplora.port})"
    + " and Electrum (${hostPort rbitcoin.electrum.address rbitcoin.electrum.port})";

  watchServers = nbLib.script "rbitcoin-space-servers" ''
    pid=$(${config.systemd.package}/bin/systemctl show -P MainPID rbitcoin.service)
    if [[ ! $pid =~ ^[1-9][0-9]*$ ]]; then
      echo "rbitcoin has no main process"
      exit 1
    fi
    owned() {
      ${rbitcoin.esplora.portOwnedBy} "$pid" && ${rbitcoin.electrum.portOwnedBy} "$pid"
    }
    if ! owned; then
      echo "Waiting for rbitcoin to listen on ${servers}"
      until owned; do sleep 5; done
    fi
    touch '${serversOwned}'
    echo "rbitcoin holds its ${servers} ports"
    # Exiting removes the runtime directory, stops the explorer, and the unit
    # restarts and waits again
    while owned; do sleep 5; done
    echo "rbitcoin no longer holds its ${servers} ports"
    rm -f '${serversOwned}'
    exit 1
  '';

  # Esplora and Electrum open only once rbitcoin has caught up, and its
  # address index too. Wait for them here, not in a start job, which would
  # block for hours or days during the sync, and with it multi-user.target
  # and nixos-rebuild switch.
  start = pkgs.writers.writeBash "rbitcoin-space-start" ''
    set -euo pipefail
    if [[ ! -e '${serversOwned}' ]]; then
      echo "Waiting for rbitcoin's ${servers} servers"
      until [[ -e '${serversOwned}' ]]; do sleep 5; done
    fi
    exec ${getExe cfg.package}
  '';
in {
  inherit options;

  config = mkIf cfg.enable {
    assertions = [
      { assertion = !(elem dataDir nbLib.sharedDirs) && all (dir:
          dir != dataDir && !(hasPrefix "${dir}/" dataDir || hasPrefix "${dataDir}/" dir)
        ) nodeDirs;
        message = ''
          services.rbitcoin-space.dataDir must be a dedicated directory, not a shared
          path or one overlapping rbitcoin's or bitcoind's data directories.
          The explorer takes ownership of ${dataDir} with mode 0700.
        '';
      }
      { assertion = supported;
        message = ''
          services.rbitcoin-space supports services.rbitcoin.network mainnet, signet,
          testnet4 and regtest, not ${rbitcoin.network}.
        '';
      }
      { assertion = all (name: !(cfg.settings ? ${name})) managed;
        message = ''
          services.rbitcoin-space.settings must not set ${concatStringsSep ", "
            (filter (name: cfg.settings ? ${name}) managed)}: the module sets these.
          The explorer calls rbitcoin's RPC through its unix socket, which takes
          no credentials.
        '';
      }
      # Against an older rbitcoin, Esplora returns empty address histories
      # without an error, and the explorer stores some of them in its ledger.
      { assertion = versionAtLeast rbitcoin.package.version "0.10.0";
        message = ''
          services.rbitcoin-space requires rbitcoin 0.10.0 or later, but
          services.rbitcoin.package is ${rbitcoin.package.version}.
          Use nixpkgs' rbitcoin 0.10.0 or later (the default).
        '';
      }
    ];

    services.rbitcoin = {
      enable = true;
      electrum.enable = true;
      esplora.enable = true;
    };

    systemd.tmpfiles.rules = [
      "d ${nbLib.unitPath dataDir} 0700 ${cfg.user} ${cfg.group} - -"
    ];

    systemd.services.rbitcoin-space = {
      description = "rbitcoin.space block explorer";
      # It stops and starts with rbitcoin: BindsTo stops it whenever rbitcoin
      # stops (also on a crash), PartOf repeats an explicit restart, and
      # WantedBy rbitcoin starts it with every start of rbitcoin, including
      # an automatic restart after a crash.
      # It also runs only while rbitcoin holds its Esplora and Electrum
      # ports, as the explorer keeps its connections: rbitcoin can close its
      # listeners while its process runs on (a shutdown that is still
      # flushing, an accept error), and another user could take a port then.
      # So it binds to the unit that watches them and stops when it exits.
      # WantedBy starts it again with that unit, and BindsTo also starts it
      # when only the explorer starts, as in a switch that adds it to a
      # running rbitcoin. Not After: the start script waits for the ports
      # instead of a start job, which would hold up multi-user.target and
      # nixos-rebuild switch until rbitcoin holds them.
      # Not Upholds: it would restart a stopped explorer at once, undoing
      # `systemctl stop` and the stop half of a nixos-rebuild switch.
      wantedBy = [ "multi-user.target" "rbitcoin.service" watcher ];
      bindsTo = [ "rbitcoin.service" watcher ];
      partOf = [ "rbitcoin.service" ];
      after = [ "rbitcoin.service" ];
      environment = mapAttrs (_: toEnv) env;
      serviceConfig = nbLib.defaultHardening // {
        ExecStart = start;
        User = cfg.user;
        Group = cfg.group;
        Restart = "on-failure";
        RestartSec = "10s";
        ReadWritePaths = [ (nbLib.unitPath dataDir) ];
        # One descriptor per open socket; it serves up to 1,024 connections
        LimitNOFILE = 65536;
      } // nbLib.allowedIPAddresses cfg.tor.enforce;
    };

    systemd.services.rbitcoin-space-servers = {
      description = "Watch that rbitcoin holds the ports rbitcoin.space reads";
      # Starts and stops with rbitcoin. Stopping
      # removes the runtime directory and `serversOwned` with it.
      wantedBy = [ "rbitcoin.service" ];
      bindsTo = [ "rbitcoin.service" ];
      partOf = [ "rbitcoin.service" ];
      after = [ "rbitcoin.service" ];
      serviceConfig = {
        # Waits without blocking a start job, and runs for as long as
        # rbitcoin holds the ports
        Type = "exec";
        ExecStart = watchServers;
        # root, to see which process holds the ports
        User = "root";
        Group = cfg.group;
        RuntimeDirectory = "rbitcoin-space-servers";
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
      # Connect to rbitcoin's RPC socket
      extraGroups = [ "rbitcoinrpc" ];
    };
    users.groups.${cfg.group} = {};
  };
}
