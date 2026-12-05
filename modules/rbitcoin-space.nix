{ config, lib, pkgs, ... }:

with lib;
let
  options.services.rbitcoin-space = {
    enable = mkEnableOption ''
      rbitcoin.space, a block explorer for rbitcoin with a live mempool, blocks,
      mining pages and an Esplora-compatible API.
      It enables {option}`services.rbitcoin` with its JSON-RPC, Electrum and
      Esplora servers and the address index'';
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
    DATA_DIR = cfg.dataDir;
    BROADCAST_ENABLED = cfg.broadcast;
    # The service runs under systemd, which adds its own timestamps
    LOG_FORMAT = "text";
    "${net}_RPC_HOST" = nbLib.address rbitcoin.rpc.address;
    "${net}_RPC_PORT" = rbitcoin.rpc.port;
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

  # Units that run while rbitcoin holds the RPC port and the Esplora and
  # Electrum ports
  watchers = [ "rbitcoin-rpc-cookie.service" "rbitcoin-space-servers.service" ];

  # rbitcoin opens Esplora and Electrum only once its address index reaches
  # the tip, on a fresh node days after RPC. Until then any local user can
  # listen on those ports, and the explorer would serve that listener's
  # blocks, transactions and address histories, and store its blocks.
  # `rbitcoin-space-servers` creates `serversOwned` while rbitcoin's main
  # process holds both ports, like `rbitcoin-rpc-cookie` does for the cookie.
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

  # The RPC user and password come from rbitcoin's cookie, which rbitcoin
  # replaces on every start. They are read here, at every start of this
  # service, and passed in the environment (readable only by this user),
  # never on the command line or in the Nix store.
  # The cookie is published only once rbitcoin holds its RPC port (see
  # `services.rbitcoin.rpc.cookieFile`), and Esplora and Electrum open later
  # still. Wait for them here, not in a start job, which would block for
  # hours or days during the sync, and with it multi-user.target and
  # nixos-rebuild switch.
  start = pkgs.writers.writeBash "rbitcoin-space-start" ''
    set -euo pipefail
    if [[ ! -e '${rbitcoin.rpc.cookieFile}' ]]; then
      echo "Waiting for rbitcoin's RPC cookie at ${rbitcoin.rpc.cookieFile}"
      until [[ -e '${rbitcoin.rpc.cookieFile}' ]]; do sleep 5; done
    fi
    if [[ ! -e '${serversOwned}' ]]; then
      echo "Waiting for rbitcoin's ${servers} servers"
      until [[ -e '${serversOwned}' ]]; do sleep 5; done
    fi
    # The cookie is `user:password` with no trailing newline, so `read`
    # returns 1 at the end of the file even though it read the line.
    IFS=: read -r user password < '${rbitcoin.rpc.cookieFile}' || [[ $password ]]
    export ${net}_RPC_USER=$user ${net}_RPC_PASSWORD=$password
    exec ${getExe cfg.package}
  '';
in {
  inherit options;

  config = mkIf cfg.enable {
    assertions = [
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
          The RPC credentials come from rbitcoin's cookie at runtime; anything in
          `settings` is copied to the world-readable Nix store.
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
      rpc.enable = true;
      electrum.enable = true;
      esplora.enable = true;
    };

    systemd.tmpfiles.rules = [
      "d '${cfg.dataDir}' 0700 ${cfg.user} ${cfg.group} - -"
    ];

    systemd.services.rbitcoin-space = {
      description = "rbitcoin.space block explorer";
      # Every rbitcoin start writes a new RPC cookie, and the explorer reads it
      # only at its own start. So it stops and starts with rbitcoin: BindsTo
      # stops it whenever rbitcoin stops (also on a crash), PartOf repeats an
      # explicit restart, and WantedBy rbitcoin starts it with every start of
      # rbitcoin, including an automatic restart after a crash.
      # It also runs only while rbitcoin holds its ports, as the explorer
      # keeps its connections and its cookie: rbitcoin can close its
      # listeners while its process runs on (a shutdown that is still
      # flushing, an accept error), and another user could take a port then.
      # So it binds to the units that watch them and stops when either
      # exits. WantedBy starts it again with them, and BindsTo also starts
      # them when only the explorer starts, as in a switch that adds it to a
      # running rbitcoin. Not After: the start script waits for the ports
      # instead of a start job, which would hold up multi-user.target and
      # nixos-rebuild switch until rbitcoin holds them.
      # Not Upholds: it would restart a stopped explorer at once, undoing
      # `systemctl stop` and the stop half of a nixos-rebuild switch.
      wantedBy = [ "multi-user.target" "rbitcoin.service" ] ++ watchers;
      bindsTo = [ "rbitcoin.service" ] ++ watchers;
      partOf = [ "rbitcoin.service" ];
      after = [ "rbitcoin.service" ];
      environment = mapAttrs (_: toEnv) env;
      serviceConfig = nbLib.defaultHardening // {
        ExecStart = start;
        User = cfg.user;
        Group = cfg.group;
        Restart = "on-failure";
        RestartSec = "10s";
        ReadWritePaths = [ cfg.dataDir ];
        # One descriptor per open socket; it serves up to 1,024 connections
        LimitNOFILE = 65536;
      } // nbLib.allowedIPAddresses cfg.tor.enforce;
    };

    systemd.services.rbitcoin-space-servers = {
      description = "Watch that rbitcoin holds the ports rbitcoin.space reads";
      # Starts and stops with rbitcoin, like `rbitcoin-rpc-cookie`. Stopping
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
      # Read rbitcoin's RPC cookie
      extraGroups = [ "rbitcoinrpc" ];
    };
    users.groups.${cfg.group} = {};
  };
}
