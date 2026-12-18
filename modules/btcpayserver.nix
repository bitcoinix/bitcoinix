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
        description = "The package providing btcpayserver binaries. Without netns-isolation, it needs bitcoinix's client address patch. With a `lightningBackend`, it needs bitcoinix's `certthumbprint` patch.";
      };
      dataDir = mkOption {
        type = types.path;
        default = "/var/lib/btcpayserver";
        description = "The data directory for btcpayserver.";
      };
      lightningBackend = mkOption {
        type = types.nullOr (types.enum [ "clightning" "lnd" ]);
        default = null;
        description = ''
          The lightning node implementation to use.

          With `clightning`, BTCPay Server connects through clnrest, which this
          enables, with its own rune. The rune allows only the methods that BTCPay
          Server calls. They include paying (`xpay`, `xkeysend`) and opening
          channels (`fundchannel`), but not `withdraw`, `close` or `plugin`.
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
  '');
  btcpayserverCmd = bind:
    "${cfg.btcpayserver.package}/bin/btcpayserver --conf=${btcpayserverConfig bind} --datadir='${cfg.btcpayserver.dataDir}'";

  lightningBackend = cfg.btcpayserver.lightningBackend;
  inherit (cfg.clightning.plugins) clnrest;
  # BTCPay 2.5.0 no longer reads a Lightning node's cert from a file. It accepts
  # the cert whose SHA-256 matches `certthumbprint`
  # (pkgs/btcpayserver/lnd-certthumbprint.patch). The certs of lnd and clnrest
  # are generated on the node, so this wrapper adds the fingerprint at start and
  # passes the connection string in BTCPAY_BTCLIGHTNING.
  # Usage: pinCert <cert> <connection string> <command>...
  pinCert = nbLib.script "btcpayserver-pin-cert" ''
    fingerprint=$(${pkgs.openssl}/bin/openssl x509 -noout -fingerprint -sha256 -in "$1")
    export BTCPAY_BTCLIGHTNING="$2;certthumbprint=''${fingerprint#*=}"
    shift 2
    exec "$@"
  '';
  # Runs as root after each start of the Lightning node, also after `Restart=`.
  # The node reads its cert only at start, and BTCPay pins it only at its own
  # start. setup-secrets can replace lnd's cert without changing its alt names,
  # for example when a restored secrets dir lacks `lnd-cert`, and then restarts
  # lnd (./lnd.nix). clnrest creates a new cert when its cert is missing.
  # So when the node starts with another cert than the one BTCPay pinned,
  # restart BTCPay.
  # - name: the cert's server
  # - printCert: a command that prints the cert
  # - checkCopies: bash code that restarts BTCPay when its other copies are stale
  # Returns a root command, see `nbLib.rootScript`. It runs only at the node's
  # start, so the restarts can't loop.
  repinCert = { name, printCert, checkCopies ? "" }: let
    systemctl = "${config.systemd.package}/bin/systemctl";
    grep = "${pkgs.gnugrep}/bin/grep";
  in nbLib.rootScript "btcpayserver-repin-${name}-cert" ''
    pid=$(${systemctl} show -P MainPID btcpayserver.service)
    # BTCPay isn't running. Its next start pins the current cert.
    [[ $pid && $pid != 0 ]] || exit 0
    restart() {
      echo "$1 Restart BTCPay Server."
      # `--job-mode=fail`: a queued job of BTCPay's unit starts or stops it anyway
      ${systemctl} try-restart --no-block --job-mode=fail btcpayserver.service
    }
    # BTCPay runs without its Lightning node, see `pinClnrestCert`. Its start
    # makes the copies, so restart it also when the cert can't be read here.
    # A failed read counts as a missing pin.
    if ! ${grep} -qz '^BTCPAY_BTCLIGHTNING=' "/proc/$pid/environ"; then
      restart "BTCPay Server runs without its Lightning node."
      exit 0
    fi
    ${checkCopies}
    # Without the cert, leave BTCPay running with its pin
    if ! cert=$(${printCert}) || [[ ! $cert ]]; then
      echo "Error: Can't read ${name}'s cert" >&2
      exit 1
    fi
    fingerprint=$(${pkgs.openssl}/bin/openssl x509 -noout -fingerprint -sha256 <<< "$cert")
    # `pinCert` adds the pin at the end of BTCPay's environment variable.
    # A failed read counts as another pin.
    if ! ${grep} -qzx "BTCPAY_BTCLIGHTNING=.*;certthumbprint=''${fingerprint#*=}" "/proc/$pid/environ"; then
      restart "${name}'s cert differs from the cert that BTCPay Server pinned."
    fi
  '';
  # Bash code for the root scripts that run at clightning's start. It defines
  # `readAs <user> <file>`, which prints up to 64 KiB of the file, read as the
  # user who can write its dir. The user's own processes, like a reader blocked
  # on a FIFO in place of the file or one that the user stopped, must not hold
  # clightning's start. So root bounds the read, and the reader writes to a temp
  # file of root's instead of the pipe that the caller waits on.
  readAs = let
    coreutils = "${pkgs.coreutils}/bin";
  in ''
    readTmp=$(${coreutils}/mktemp)
    trap 'rm -f "$readTmp"' EXIT
    readAs() {
      ${coreutils}/timeout -k 2 10 ${pkgs.util-linux}/bin/runuser -u "$1" -- \
        ${coreutils}/head -c 65536 -- "$2" > "$readTmp" || return
      ${coreutils}/cat "$readTmp"
    }
  '';
  # BTCPay's client rejects a rune copy that differs from clightning's stored
  # rune, for example a truncated one, and its cert pin can still match. So
  # restart BTCPay, whose start rewrites the copy. Compare without whitespace.
  checkRuneCopy = ''
    ${readAs}
    stored=$(readAs ${cfg.clightning.user} '${storedRune}') || stored=
    copy=$(readAs ${cfg.btcpayserver.user} '${runeCopy}') || copy=
    if [[ ! $copy || ''${copy//[[:space:]]/} != "''${stored//[[:space:]]/}" ]]; then
      restart "BTCPay Server's rune copy differs from Core Lightning's stored rune."
      exit 0
    fi
  '';
  # Root asks clightning and reads clnrest's cert as the clightning user, who
  # can write lightningd's RPC socket and clnrest's cert dir. Ask clightning
  # for clnrest's cert dir, which `clnrest-certs` can change. The timeout keeps
  # a hanging RPC from failing clightning's start.
  printClnrestCert = nbLib.script "btcpayserver-print-clnrest-cert" ''
    ${readAs}
    asClightning() {
      ${pkgs.util-linux}/bin/runuser -u ${cfg.clightning.user} -- "$@"
    }
    if ! response=$(asClightning ${pkgs.coreutils}/bin/timeout 60 \
                      ${cfg.clightning.cli}/bin/lightning-cli listconfigs clnrest-certs) ||
       ! cert=$(${clnrest.serverCertPathFromConfigs} <<< "$response"); then
      echo "Error: Can't get clnrest's cert dir from clightning: $response" >&2
      exit 1
    fi
    readAs ${cfg.clightning.user} "$cert"
  '';

  # BTCPay's clightning rune allows only the methods that BTCPay's Core Lightning
  # client (BTCPayServer.Lightning.CLightning) calls. These include paying and
  # opening channels, which BTCPay's payouts and channel page need, but not
  # `withdraw`, `close` or `plugin`. So when a BTCPay update calls another
  # method, add it here.
  clightningMethods = [
    "connect" "delinvoice" "fundchannel" "getinfo" "invoice" "listchannels"
    "listfunds" "listinvoices" "listpays" "listpeerchannels" "newaddr"
    "waitanyinvoice" "xkeysend" "xpay"
  ];
  # Installed as the btcpayserver user by `btcpayserver-create-clnrest-rune-file`
  runeCopy = "${cfg.btcpayserver.dataDir}/clightning-rune";
  # Where `clnrest.runeScript` keeps the rune for `name = "btcpayserver"`.
  # test/configuration.nix checks that both scripts use this path.
  storedRune = "${cfg.clightning.networkDir}/btcpayserver-rune";
  base64urlChars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-";
  clnrestCertCopy = "${cfg.btcpayserver.dataDir}/clnrest-cert.pem";
  clnrestConnection = "type=clightning;" +
    "server=https://${nbLib.addressWithPort clnrest.address clnrest.port}/;" +
    "runefilepath=${runeCopy}";
  # While a copy is missing, BTCPay starts without its Lightning node. This
  # happens when clightning is down at BTCPay's first start, before the rune
  # script made the copies. clightning's next start then restarts BTCPay, see
  # `repinCert`. lnd's cert is in the secrets dir, so without it BTCPay's start
  # fails, and `Restart=` tries again.
  # Usage: pinClnrestCert <command>...
  pinClnrestCert = nbLib.script "btcpayserver-pin-clnrest-cert" ''
    # Also when a copy isn't a readable file, the rune isn't URL-safe base64 of at
    # least 32 bytes, like BTCPay's client requires, or openssl can't read the
    # cert. BTCPay's start would fail, or its client reject the rune.
    # The characters are spelled out: in some locales, `A-Z` misses ASCII letters.
    if ! [[ -f '${runeCopy}' && -r '${runeCopy}' && -f '${clnrestCertCopy}' && -r '${clnrestCertCopy}' ]] ||
       ! [[ $(< '${runeCopy}') =~ ^[[:space:]]*[${base64urlChars}]{43,}={0,2}[[:space:]]*$ ]] ||
       ! ${pkgs.openssl}/bin/openssl x509 -noout -in '${clnrestCertCopy}' 2>/dev/null; then
      echo "Warning: The copy of BTCPay Server's rune or of clnrest's cert is missing, empty," \
           "unreadable or invalid." \
           "Start BTCPay Server without its Lightning node." >&2
      unset BTCPAY_BTCLIGHTNING
      exec "$@"
    fi
    exec ${pinCert} '${clnrestCertCopy}' '${clnrestConnection}' "$@"
  '';
  # The BTCPay units that run as clightning's user or in its group: through the
  # unit's user, its primary group (the unit's `Group`, else the user's group),
  # the user's extra groups, the unit's `SupplementaryGroups` or the members of
  # clightning's group. This matches names, so numeric IDs aren't checked.
  clightningAccess = filter (unit: let
    # Reading a unit's settings evaluates all of them. btcpayserver-admin's script
    # builds BTCPay's config, which fails when Tor doesn't listen on its SOCKS
    # address. Then this check skips the unit, so the 0.2.2 notice for that error
    # is shown. Such a system doesn't build anyway.
    serviceResult = builtins.tryEval (config.systemd.services.${unit}.serviceConfig or {});
    service = if serviceResult.success then serviceResult.value else {};
    userName = toString (service.User or cfg.btcpayserver.user);
    user = config.users.users.${userName} or {};
    # A list, or a string of groups that whitespace separates
    unitGroups = filter (group: isString group && group != "") (concatMap
      (groups: builtins.split "[[:space:]]+" (toString groups))
      (toList (service.SupplementaryGroups or [])));
    groups = [ (toString (service.Group or user.group or "")) ] ++ user.extraGroups or [] ++ unitGroups;
  in service != {} && (userName == cfg.clightning.user || elem cfg.clightning.group groups
     || elem userName (config.users.groups.${cfg.clightning.group}.members or [])))
    # The proxy runs as BTCPay's user without netns-isolation
    [ "btcpayserver" "btcpayserver-admin" "btcpayserver-proxy" ];
  # Prepended to BTCPay's command
  lightningWrapper = {
    lnd = "${pinCert} '${config.services.lnd.certPath}' '" +
      "type=lnd-rest;" +
      "server=https://${nbLib.addressWithPort cfg.lnd.restAddress cfg.lnd.restPort}/;" +
      "macaroonfilepath=/run/lnd/btcpayserver.macaroon'";
    clightning = pinClnrestCert;
  }.${lightningBackend};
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
    assertions = optional (lightningBackend == "clightning")
      { assertion = cfg.clightning.enable && clnrest.enable;
        message = ''
          BTCPay Server: `services.btcpayserver.lightningBackend = "clightning"` connects
          to Core Lightning through clnrest. Don't disable `services.clightning` or
          `services.clightning.plugins.clnrest`.
        '';
      }
    # Also with lnd: Core Lightning's user and group can use lightningd's RPC socket
    ++ optional cfg.clightning.enable
      { assertion = clightningAccess == [];
        message = ''
          BTCPay Server gets Core Lightning's user `${cfg.clightning.user}` or group
          `${cfg.clightning.group}` in units ${concatMapStringsSep ", " (unit: "`${unit}`") clightningAccess}.
          This gives it lightningd's RPC socket, which allows every method. Remove them
          from `services.btcpayserver.user` and `group`, the user's `group` and
          `extraGroups` in `users.users`, the group's `members` in `users.groups`, and
          the units' `User`, `Group` and `SupplementaryGroups`.
        '';
      };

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
    services.clightning = mkIf (lightningBackend == "clightning") {
      enable = true;
      plugins.clnrest.enable = true;
    };
    services.lnd = mkIf (lightningBackend == "lnd") {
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

    # BTCPay pins the node's cert at its own start. `-`: the node starts also
    # when this fails. Root runs it, which systemctl needs.
    systemd.services.lnd = mkIf (lightningBackend == "lnd") {
      serviceConfig.ExecStartPost = [
        "-${repinCert { name = "lnd"; printCert = "${pkgs.coreutils}/bin/cat '${config.services.lnd.certPath}'"; }}"
      ];
    };
    # Runs after clightning's `postStart`, which waits until clnrest listens
    systemd.services.clightning = mkIf (lightningBackend == "clightning") {
      serviceConfig.ExecStartPost = [
        "-${repinCert { name = "clnrest"; printCert = printClnrestCert; checkCopies = checkRuneCopy; }}"
      ];
    };

    systemd.services.btcpayserver = let
      units = [ "nbxplorer.service" ]
        ++ optional (lightningBackend != null) "${lightningBackend}.service";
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
        # `-`: like with lnd, BTCPay also starts while its node is down. It then
        # uses the copies of the rune and cert from its last start, and
        # clightning's start restarts BTCPay when clnrest's cert changed.
        ExecStartPre = optional (lightningBackend == "clightning") ("-" + clnrest.runeScript {
          name = "btcpayserver";
          label = "BTCPay Server";
          inherit (cfg.btcpayserver) user group;
          methods = clightningMethods;
          runeDest = runeCopy;
          certDest = clnrestCertCopy;
        });
        # A list, which NixOS writes as one `ExecStart=` line. Reading this
        # unit's other settings, as the proxy socket does when it copies the
        # slice and network filters, then doesn't build the config file. Its
        # `socksendpoint` throws when Tor doesn't listen on its SOCKS address,
        # and the 0.2.2 versioning notice must report that first.
        ExecStart = [ (optionalString (lightningBackend != null) "${lightningWrapper} "
          + btcpayserverCmd cfg.btcpayserver.address) ];
        # With a Lightning backend, the first word of `ExecStart` is a wrapper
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

        # Loopback is the only interface in this namespace. So BTCPay can't reach
        # the Lightning node, and runs without it. With clightning, the copies of
        # the rune and cert don't exist before BTCPay's first start.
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
      extraGroups = [ cfg.nbxplorer.group ];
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
