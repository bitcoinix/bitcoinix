{ config, lib, pkgs, ... }:

with lib;
let
  options.services = {
    btcpayserver = {
      enable = mkEnableOption "btcpayserver, a self-hosted Bitcoin payment processor";
      address = mkOption {
        type = nbLib.types.ipAddress;
        default = "127.0.0.1";
        description = "Address to listen on.";
      };
      port = mkOption {
        type = nbLib.types.nonZeroPort;
        default = 23000;
        description = "Port to listen on.";
      };
      package = mkOption {
        type = types.package;
        default = config.nix-bitcoin.pkgs.btcpayserver;
        defaultText = "config.nix-bitcoin.pkgs.btcpayserver";
        description = "The package providing btcpayserver binaries. Without netns-isolation, it needs bitcoinix's client address patch. With `lightningBackend = \"lnd\"`, it needs bitcoinix's `certthumbprint` patch.";
      };
      dataDir = mkOption {
        type = types.path;
        # A path literal in a string would copy the data dir into the Nix store
        apply = toString;
        default = "/var/lib/btcpayserver";
        description = "The data directory for btcpayserver.";
      };
      lightningBackend = mkOption {
        type = types.nullOr (types.enum [ "clightning" "lnd" ]);
        default = null;
        description = ''
          The lightning node implementation to use.

          With `clightning`, BTCPay Server has full control of the Lightning node,
          including its funds. It uses lightningd's RPC socket, which allows every
          method, like `pay`, `withdraw` and `fundchannel`.
          With `lnd`, BTCPay Server gets its own macaroon, which can't send funds
          or open or close channels. Use `lnd` when you want BTCPay Server limited.
          Neither backend limits a hot wallet in BTCPay Server. Switching away from
          `clightning` stops Core Lightning unless `services.clightning.enable` is set,
          and then lnd needs another port than Core Lightning.
          See docs/service/btcpayserver.md, "Lightning backend".
        '';
      };
      rootpath = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "btcpayserver";
        description = "The prefix for root-relative btcpayserver URLs.";
      };
      user = mkOption {
        type = types.str;
        default = "btcpayserver";
        description = "The user as which to run btcpayserver.";
      };
      group = mkOption {
        type = types.str;
        default = cfg.btcpayserver.user;
        description = "The group as which to run btcpayserver.";
      };
      tor.enforce = nbLib.tor.enforce;
    };

    nbxplorer = {
      enable = mkOption {
        # This option is only used by netns-isolation
        internal = true;
        default = cfg.btcpayserver.enable;
        description = ''
          nbxplorer is always enabled when btcpayserver is enabled.
        '';
      };
      package = mkOption {
        type = types.package;
        default = config.nix-bitcoin.pkgs.nbxplorer;
        defaultText = "config.nix-bitcoin.pkgs.nbxplorer";
        description = "The package providing nbxplorer binaries.";
      };
      address = mkOption {
        type = nbLib.types.ipAddress;
        default = "127.0.0.1";
        description = "Address to listen on.";
      };
      port = mkOption {
        type = nbLib.types.nonZeroPort;
        default = 24444;
        description = "Port to listen on.";
      };
      dataDir = mkOption {
        type = types.path;
        # A path literal in a string would copy the data dir into the Nix store
        apply = toString;
        default = "/var/lib/nbxplorer";
        description = "The data directory for nbxplorer.";
      };
      user = mkOption {
        type = types.str;
        default = "nbxplorer";
        description = "The user as which to run nbxplorer.";
      };
      group = mkOption {
        type = types.str;
        default = cfg.nbxplorer.user;
        description = "The group as which to run nbxplorer.";
      };
      tor.enforce = nbLib.tor.enforce;
    };
  };

  cfg = config.services;
  nbLib = config.nix-bitcoin.lib;

  inherit (config.services) bitcoind;
  # Neither NBXplorer nor BTCPay ships an appsettings*.json; their settings
  # come from the config file we write (loaded without reload). So the generic
  # host's reload-on-change watcher has nothing to watch and would only ever
  # walk the content root recursively. Turn it off.
  dotnetNoReload = { DOTNET_hostBuilder__reloadConfigOnChange = "false"; };

  nbExplorerUrl = "http://${nbLib.addressWithPort cfg.nbxplorer.address cfg.nbxplorer.port}/";
  nbExplorerNetworkDir = nbLib.networkName {
    mainnet = "Main";
    regtest = "RegTest";
    signet = "Signet";
    testnet4 = "Testnet4";
  };
  nbExplorerCookie = "${cfg.nbxplorer.dataDir}/${nbExplorerNetworkDir}/.cookie";
  # Without `socksendpoint`, BTCPay connects to onion hosts directly and
  # resolves their names with the system's DNS resolver. Without the Tor client,
  # point it at a privileged port that nothing listens on, so these connections
  # fail before they leave the host.
  socksEndpoint = if nbLib.torClientEnabled
    then config.nix-bitcoin.torClientAddressWithPort
    else "127.0.0.1:1";
  # BTCPay binds to every `bind` it finds in its config file and command line
  btcpayserverConfig = bind: builtins.toFile "btcpayserver-config" (''
    network=${bitcoind.network}
    bind=${bind}
    port=${toString cfg.btcpayserver.port}
    socksendpoint=${socksEndpoint}
    btcexplorerurl=${nbExplorerUrl}
    btcexplorercookiefile=${nbExplorerCookie}
    postgres=User ID=${cfg.btcpayserver.user};Host=/run/postgresql;Database=btcpaydb
  '' + optionalString (cfg.btcpayserver.rootpath != null) ''
    rootpath=${cfg.btcpayserver.rootpath}
  '' + optionalString (cfg.btcpayserver.lightningBackend == "clightning") ''
    btclightning=type=clightning;server=unix:///${cfg.clightning.networkDir}/lightning-rpc
  '');
  # BTCPay 2.5.0 no longer reads lnd's cert from a file. It accepts the cert
  # whose SHA-256 matches `certthumbprint` (pkgs/btcpayserver/lnd-certthumbprint.patch).
  # lnd's cert is generated on the node, so this wrapper adds the fingerprint at
  # start and passes the connection string in BTCPAY_BTCLIGHTNING.
  # Usage: pinLndCert <cert> <connection string> <command>...
  pinLndCert = nbLib.script "btcpayserver-pin-lnd-cert" ''
    fingerprint=$(${pkgs.openssl}/bin/openssl x509 -noout -fingerprint -sha256 -in "$1")
    export BTCPAY_BTCLIGHTNING="$2;certthumbprint=''${fingerprint#*=}"
    shift 2
    exec "$@"
  '';
  # Runs as root after each start of lnd, also after `Restart=`. lnd reads its
  # cert only at start, and BTCPay pins it only at its own start. setup-secrets
  # can replace the cert without changing its alt names, for example when a
  # restored secrets dir lacks `lnd-cert`, and then restarts lnd (./lnd.nix).
  # So when lnd starts with another cert than the one BTCPay pinned, restart
  # BTCPay.
  repinLndCert = let
    systemctl = "${config.systemd.package}/bin/systemctl";
  in nbLib.script "btcpayserver-repin-lnd-cert" ''
    pid=$(${systemctl} show -P MainPID btcpayserver.service)
    # BTCPay isn't running. Its next start pins the current cert.
    [[ $pid && $pid != 0 ]] || exit 0
    fingerprint=$(${pkgs.openssl}/bin/openssl x509 -noout -fingerprint -sha256 -in '${config.services.lnd.certPath}')
    # `pinLndCert` adds the pin at the end of BTCPay's environment variable.
    # A failed read counts as another pin.
    if ! ${pkgs.gnugrep}/bin/grep -qzx "BTCPAY_BTCLIGHTNING=.*;certthumbprint=''${fingerprint#*=}" "/proc/$pid/environ"; then
      echo "lnd's cert differs from the cert that BTCPay Server pinned. Restart BTCPay Server."
      # `--job-mode=fail`: a queued job of BTCPay's unit starts or stops it anyway
      ${systemctl} try-restart --no-block --job-mode=fail btcpayserver.service
    fi
  '';
  lndConnection = "type=lnd-rest;" +
    "server=https://${nbLib.addressWithPort cfg.lnd.restAddress cfg.lnd.restPort}/;" +
    "macaroonfilepath=/run/lnd/btcpayserver.macaroon";
  btcpayserverCmd = bind:
    optionalString (cfg.btcpayserver.lightningBackend == "lnd")
      "${pinLndCert} '${config.services.lnd.certPath}' '${lndConnection}' " +
    "${cfg.btcpayserver.package}/bin/btcpayserver --conf=${btcpayserverConfig bind} --datadir='${cfg.btcpayserver.dataDir}'";
  # The settings that both btcpayserver and btcpayserver-admin run BTCPay with
  btcpayserverServiceConfig = nbLib.defaultHardening // {
    User = cfg.btcpayserver.user;
    # Since 2.4.0, btcpayserver uses `Host.CreateDefaultBuilder`, which sets the
    # ASP.NET content root to the working directory instead of the app directory.
    # The web root (`wwwroot`) is resolved relative to the content root, so
    # btcpayserver must be started from its app directory.
    WorkingDirectory = "${cfg.btcpayserver.package}/lib/btcpayserver";
    ReadWritePaths = [ cfg.btcpayserver.dataDir ];
    MemoryDenyWriteExecute = false;
  };

  adminEmail = "admin@localhost";
  adminPasswordFile = "${config.nix-bitcoin.secretsDir}/btcpayserver-admin-password";
  # BTCPay adds a missing leading `/` to `rootpath`, and `/` means no prefix
  rootPath = optionalString (cfg.btcpayserver.rootpath != null)
    (removeSuffix "/" "/${removePrefix "/" cfg.btcpayserver.rootpath}");
  apiUrl = "http://127.0.0.1:${toString cfg.btcpayserver.port}${rootPath}/api/v1";

  # Any local user could take BTCPay's port while BTCPay is stopped and collect
  # the admin password. So a socket unit holds the port, and `btcpayserver-proxy`
  # relays each connection to BTCPay's unix socket. With netns-isolation, only
  # root can enter BTCPay's namespace, so BTCPay listens on its address directly.
  useProxy = !config.nix-bitcoin.netns-isolation.enable;
  # In BTCPay's runtime dir, which only BTCPay's user can open.
  # BTCPay's rate limits need a client address, which a unix socket connection
  # doesn't have. Our patch in pkgs/btcpayserver makes it 127.0.0.1.
  socketPath = "/run/btcpayserver/btcpayserver.sock";
in {
  imports = [ (import ./web-interface-proxy.nix {
    name = "btcpayserver";
    inherit socketPath;
    inherit (cfg.btcpayserver) user;
    # Checkout pages keep a WebSocket open, and BTCPay is often public. 256
    # connections would let anyone lock out the merchant. Kestrel has no limit.
    connectionsMax = 4096;
  }) ];
  inherit options;

  config = mkIf cfg.btcpayserver.enable {
    services.bitcoind = {
      enable = true;
      rpc.users.btcpayserver = {
        passwordHMACFromFile = true;
        # nbxplorer probes these via NBitcoin's ScanRPCCapabilities. Without
        # getblockfrompeer it can't fetch pruned blocks.
        # scantxoutset is left out: a scan takes minutes of CPU, and this user is
        # reachable from the web app. Without it, nbxplorer disables UTXO set
        # scans and its scan endpoint returns `scanutxoset-not-suported`.
        # See examples/configuration.nix for how to grant it.
        rpcwhitelist = cfg.bitcoind.rpc.users.public.rpcwhitelist ++ [
          "getblockfrompeer"
        ];
      };
      listenWhitelisted = true;
    };
    services.clightning.enable = mkIf (cfg.btcpayserver.lightningBackend == "clightning") true;
    services.lnd = mkIf (cfg.btcpayserver.lightningBackend == "lnd") {
      enable = true;
      macaroons.btcpayserver = {
        inherit (cfg.btcpayserver) user;
        permissions = ''{"entity":"info","action":"read"},{"entity":"onchain","action":"read"},{"entity":"offchain","action":"read"},{"entity":"address","action":"read"},{"entity":"message","action":"read"},{"entity":"peers","action":"read"},{"entity":"signer","action":"read"},{"entity":"invoices","action":"read"},{"entity":"invoices","action":"write"},{"entity":"address","action":"write"}'';
      };
    };
    services.postgresql = {
      enable = true;
      ensureDatabases = [
        "btcpaydb" # This name is kept for backwards compatibility
        "nbxplorer"
      ];
      ensureUsers = [
        { name = cfg.btcpayserver.user; }
        { name = cfg.nbxplorer.user; }
      ];
    };
    systemd.services.postgresql-setup.postStart = ''
      psql -tAc '
        ALTER DATABASE "btcpaydb" OWNER TO "${cfg.btcpayserver.user}";
        ALTER DATABASE "nbxplorer" OWNER TO "${cfg.nbxplorer.user}";
      '
    '';

    systemd.tmpfiles.rules = [
      "d '${cfg.nbxplorer.dataDir}' 0770 ${cfg.nbxplorer.user} ${cfg.nbxplorer.group} - -"
      "d '${cfg.btcpayserver.dataDir}' 0770 ${cfg.btcpayserver.user} ${cfg.btcpayserver.group} - -"
    ];

    systemd.services.nbxplorer = let
      configFile = builtins.toFile "config" ''
        network=${bitcoind.network}
        btcrpcuser=${cfg.bitcoind.rpc.users.btcpayserver.name}
        btcrpcurl=http://${nbLib.addressWithPort bitcoind.rpc.address cfg.bitcoind.rpc.port}
        btcnodeendpoint=${nbLib.addressWithPort bitcoind.address bitcoind.whitelistedPort}
        bind=${cfg.nbxplorer.address}
        port=${toString cfg.nbxplorer.port}
        postgres=User ID=${cfg.nbxplorer.user};Host=/run/postgresql;Database=nbxplorer
      '';
    in rec {
      wantedBy = [ "multi-user.target" ];
      requires = [ "postgresql.target" ];
      # So that a switch runs setup-secrets before this (not `requires`, see ./bitcoind.nix)
      wants = [ "bitcoind.service" "nix-bitcoin-secrets.target" ];
      after = requires ++ [ "bitcoind.service" "nix-bitcoin-secrets.target" ];
      environment = dotnetNoReload;
      preStart = ''
        conf=$(
          cat ${configFile}
          echo "btcrpcpassword=$(cat ${config.nix-bitcoin.secretsDir}/bitcoin-rpcpassword-btcpayserver)"
        )
        install -T -m 600 <(echo "$conf") '${cfg.nbxplorer.dataDir}/settings.config'
      '';
      serviceConfig = nbLib.defaultHardening // {
        ExecStart = ''
          ${cfg.nbxplorer.package}/bin/nbxplorer --conf=${cfg.nbxplorer.dataDir}/settings.config \
            --datadir=${cfg.nbxplorer.dataDir}
        '';
        User = cfg.nbxplorer.user;
        # The .NET host takes its ASP.NET content root from the working
        # directory. Without an explicit one that root was `/`, and the host's
        # reload-on-change watcher registered an inotify watch on every
        # directory of the root filesystem -- the whole Nix store -- plus one
        # for each directory created afterwards. On a node that builds, this
        # exhausted the per-user inotify watch limit within days and systemd
        # then failed to set up cgroup accounting for every new unit.
        # Use the immutable app directory (as btcpayserver does), NOT the
        # data directory: a writable content root would let anything running
        # as the nbxplorer user drop an `appsettings.json` that overrides the
        # Nix-managed settings.config on the next start.
        WorkingDirectory = "${cfg.nbxplorer.package}/lib/nbxplorer";
        Restart = "on-failure";
        RestartSec = "10s";
        ReadWritePaths = [ cfg.nbxplorer.dataDir ];
        MemoryDenyWriteExecute = false;
      } // nbLib.allowedIPAddresses cfg.nbxplorer.tor.enforce;
    };

    # BTCPay pins lnd's cert at its own start. `-`: lnd starts also when this
    # fails. `+`: run as root, which systemctl needs.
    systemd.services.lnd = mkIf (cfg.btcpayserver.lightningBackend == "lnd") {
      serviceConfig.ExecStartPost = [ "-+${repinLndCert}" ];
    };

    systemd.services.btcpayserver = let
      units = [ "nbxplorer.service" ]
        ++ optional (cfg.btcpayserver.lightningBackend != null) "${cfg.btcpayserver.lightningBackend}.service";
    in rec {
      wantedBy = [ "multi-user.target" ];
      environment = dotnetNoReload // optionalAttrs useProxy {
        # Kestrel then ignores `bind` and `port` in the config file
        ASPNETCORE_Kestrel__Endpoints__Http__Url = "http://unix:${socketPath}";
      };
      requires = [ "postgresql.target" ];
      # With lnd, it reads lnd's cert from the secrets dir
      wants = units ++ [ "nix-bitcoin-secrets.target" ];
      # Its config always sets `socksendpoint`. Connect to the Tor SOCKS port
      # only while systemd holds it.
      bindsTo = config.nix-bitcoin.torSocksUnits;
      after = requires ++ units ++ [ "nix-bitcoin-secrets.target" ] ++ bindsTo;
      serviceConfig = btcpayserverServiceConfig // {
        # A list, which NixOS writes as one `ExecStart=` line. Reading this
        # unit's other settings, as the proxy socket does when it copies the
        # slice and network filters, then doesn't build the config file. Its
        # `socksendpoint` throws when Tor doesn't listen on its SOCKS address,
        # and the 0.2.2 versioning notice must report that first.
        ExecStart = [ (btcpayserverCmd cfg.btcpayserver.address) ];
        # With lnd, the first word of `ExecStart` is `pinLndCert`
        SyslogIdentifier = "btcpayserver";
        # Also restart after the program has exited successfully.
        # This is required to support restarting from the web interface after
        # interactive plugin installation.
        # Restart rate limiting is implemented via the `startLimit*` options below.
        Restart = "always";
      } // optionalAttrs useProxy {
        RuntimeDirectory = "btcpayserver";
        RuntimeDirectoryMode = "0700";
      } // nbLib.allowedIPAddresses cfg.btcpayserver.tor.enforce;
      startLimitIntervalSec = 30;
      startLimitBurst = 10;
    };

    # BTCPay Server makes the first account that registers the server admin,
    # which can use the internal Lightning node. Until then, anyone who can
    # reach its port can take that account. So create the admin before
    # btcpayserver accepts connections: run BTCPay in a private network namespace,
    # which no other process can reach, and register through its API. BTCPay
    # then closes registration, because `disable-registration` defaults to true.
    systemd.services.btcpayserver-admin = rec {
      description = "Create the BTCPay Server admin account";
      requiredBy = [ "btcpayserver.service" ];
      before = requiredBy;
      requires = [ "postgresql.target" ];
      wants = [ "nix-bitcoin-secrets.target" ];
      after = requires ++ [ "nix-bitcoin-secrets.target" ];
      environment = dotnetNoReload;
      path = [ config.services.postgresql.package pkgs.curl pkgs.jq ];
      script = ''
        # Before BTCPay's first start, the tables don't exist and psql fails
        hasAdmin=$(psql -d btcpaydb -tA 2>/dev/null <<'EOF' || true
          SELECT EXISTS (SELECT 1 FROM "AspNetUserRoles" ur
            JOIN "AspNetRoles" r ON r."Id" = ur."RoleId" WHERE r."Name" = 'ServerAdmin')
        EOF
        )
        if [[ $hasAdmin == t ]]; then
          exit 0
        fi

        # Loopback is the only interface in this namespace
        ${btcpayserverCmd "127.0.0.1"} &
        btcpay=$!
        until curl -fs -o /dev/null ${escapeShellArg "${apiUrl}/health"}; do
          kill -0 "$btcpay"
          sleep 1
        done
        status=$(
          jq -n --rawfile pw '${adminPasswordFile}' \
            '{email: "${adminEmail}", password: ($pw | sub("\n+$"; "")), isAdministrator: true}' |
          curl -sS -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' \
            -d @- ${escapeShellArg "${apiUrl}/users"}
        )
        kill "$btcpay"
        wait "$btcpay" || true
        # 401: BTCPay has an admin, which the query above didn't find
        [[ $status == 200 || $status == 201 || $status == 401 ]]
      '';
      serviceConfig = btcpayserverServiceConfig // {
        Type = "oneshot";
        PrivateNetwork = true;
        IPAddressAllow = "localhost";
        # The first start of BTCPay creates its database tables
        TimeoutStartSec = "10min";
      };
    };

    users.users.${cfg.nbxplorer.user} = {
      isSystemUser = true;
      group = cfg.nbxplorer.group;
      extraGroups = [ "bitcoinrpc-public" ];
      home = cfg.nbxplorer.dataDir;
    };
    users.groups.${cfg.nbxplorer.group} = {};
    users.users.${cfg.btcpayserver.user} = {
      isSystemUser = true;
      group = cfg.btcpayserver.group;
      extraGroups = [ cfg.nbxplorer.group ]
                    ++ optional (cfg.btcpayserver.lightningBackend == "clightning") cfg.clightning.group;
      home = cfg.btcpayserver.dataDir;
    };
    users.groups.${cfg.btcpayserver.group} = {};

    nix-bitcoin.secrets = {
      # Only NBXplorer reads this password. btcpayserver is in NBXplorer's group
      # to read the API cookie, so the group gets no access here.
      bitcoin-rpcpassword-btcpayserver = {
        user = cfg.nbxplorer.user;
        group = cfg.nbxplorer.group;
        permissions = "400";
      };
      bitcoin-HMAC-btcpayserver.user = cfg.bitcoind.user;
      btcpayserver-admin-password = {
        inherit (cfg.btcpayserver) user group;
      };
    };
    nix-bitcoin.generateSecretsCmds.btcpayserver = ''
      makeBitcoinRPCPassword btcpayserver
      makePasswordSecret btcpayserver-admin-password
    '';
  };
}
