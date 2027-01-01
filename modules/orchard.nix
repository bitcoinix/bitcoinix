{ config, lib, pkgs, ... }:

with lib;
let
  options.services.orchard = {
    enable = mkEnableOption "Orchard, a web dashboard for the local CDK Cashu mint";
    address = mkOption {
      type = nbLib.types.ipAddress;
      default = "127.0.0.1";
      description = "HTTP listen address. Use an SSH tunnel, onion service or HTTPS reverse proxy for remote access.";
    };
    port = mkOption {
      type = nbLib.types.nonZeroPort;
      default = 3321;
      description = "HTTP listen port.";
    };
    dataDir = mkOption {
      type = types.path;
      # A path literal in a string would copy the data dir into the Nix store
      apply = toString;
      default = "/var/lib/orchard";
      description = "Orchard's user database, settings encryption key and runtime configuration. Keep these together when backing up.";
    };
    setupKeyFile = mkOption {
      type = types.str;
      default = "${secretsDir}/orchard-setup-key";
      defaultText = "\${config.nix-bitcoin.secretsDir}/orchard-setup-key";
      description = ''
        Absolute path to the secret authorizing creation of the first admin
        account. The default is generated when secret generation is enabled.
        A custom file must be readable by the service user. Set it to the path
        of a runtime file, as a string. The module rejects a path in the Nix
        store, also below a NixOS link like `/run/current-system`, and a path
        through an `environment.etc` entry.
      '';
    };
    mintRpcPort = mkOption {
      type = nbLib.types.nonZeroPort;
      default = 8086;
      description = ''
        CDK management RPC port. The module enables mutual TLS and binds it to
        loopback, or the mint's private address with network namespace isolation.
        Orchard can change mint metadata, fees and keysets through this API.
        Quote payment overrides remain disabled. Nix configuration changes can
        replace changes made in Orchard.
      '';
    };
    user = mkOption {
      type = types.str;
      default = "orchard";
      description = "User running Orchard.";
    };
    group = mkOption {
      type = types.str;
      default = cfg.user;
      defaultText = "config.services.orchard.user";
      description = "Group running Orchard.";
    };
    package = mkOption {
      type = types.package;
      default = config.nix-bitcoin.pkgs.cashu-orchard;
      defaultText = "config.nix-bitcoin.pkgs.cashu-orchard";
      description = "Package providing the cashu-orchard binary.";
    };
    inherit (nbLib) tor;
  };

  cfg = config.services.orchard;
  mint = config.services.cdk-mintd;
  nbLib = config.nix-bitcoin.lib;
  torSocksUnits = optionals cfg.tor.proxy config.nix-bitcoin.torSocksUnits;
  secretsDir = config.nix-bitcoin.secretsDir;
  netns = config.nix-bitcoin.netns-isolation;
  useProxy = !netns.enable;
  socketPath = "/run/orchard/orchard.sock";
  rpcAddress = if netns.enable then netns.netns.cdk-mintd.address else "127.0.0.1";
  rpcTlsDir = "/run/orchard-rpc-tls";
  mintHost = nbLib.connectAddress mint.address;
  defaultSetupKey = cfg.setupKeyFile == "${secretsDir}/orchard-setup-key";
  # A string with store context copies the key to the store. A string can lead
  # into the store, or through `environment.etc`, which can keep the key there,
  # see `storeOrEtcPath` in ../pkgs/lib.nix.
  storedSetupKey = hasContext cfg.setupKeyFile || nbLib.storeOrEtcPath cfg.setupKeyFile;
  extraMintLoopback = optional (mintHost != "127.0.0.1"
    && builtins.match "127\\.[0-9]+\\.[0-9]+\\.[0-9]+" mintHost != null) "${mintHost}/32";
  database = "${mint.dataDir}/cdk-mintd.sqlite";
  orchardPath = toString (/. + cfg.dataDir);
  mintPath = toString (/. + mint.dataDir);
  # Membership disappears when Orchard is disabled. Only these three files,
  # never the mint's seed, BDK wallet or backend credentials, receive a read ACL.
  databaseGroup = "orchard-mint";
  mintDirectoryAcl = "user::rwx,group::---,group:${databaseGroup}:--x,mask::--x,other::---";
  databaseAcl = "user::rw-,group::---,group:${databaseGroup}:r--,mask::r--,other::---";
  openssl = "${pkgs.openssl}/bin/openssl";
  # Reapply ACLs on every Orchard start: the mint may have recreated its WAL.
  # Fail only Orchard if the filesystem doesn't support ACLs. No directory
  # default ACL is installed.
  grantDatabaseAccess = nbLib.script "orchard-database-access-as-mint" ''
    for _attempt in $(seq 1 600); do
      if [[ -f ${escapeShellArg "${database}-wal"} && -f ${escapeShellArg "${database}-shm"} ]]; then
        # Replace access ACLs so old masked entries cannot regain even reads.
        ${pkgs.acl}/bin/setfacl -P --set ${escapeShellArg mintDirectoryAcl} ${escapeShellArg mint.dataDir}
        ${pkgs.acl}/bin/setfacl -P --set ${escapeShellArg databaseAcl} \
          ${escapeShellArg database} ${escapeShellArg "${database}-wal"} ${escapeShellArg "${database}-shm"}
        exit 0
      fi
      sleep 0.1
    done
    echo "CDK SQLite WAL did not become available for Orchard" >&2
    exit 1
  '';
in {
  imports = [ (import ./web-interface-proxy.nix {
    name = "orchard";
    inherit socketPath;
    inherit (cfg) user;
  }) ];
  inherit options;

  config = mkIf cfg.enable {
    assertions = [
      { assertion = hasPrefix "/" cfg.setupKeyFile;
        message = "orchard.setupKeyFile must be an absolute path.";
      }
      { assertion = !storedSetupKey;
        message = ''
          services.orchard: set setupKeyFile to the path of a new persistent file
          outside /etc, /run, the store and `nix-bitcoin.secretsDir` that only the
          ${cfg.user} user can read, as a string, instead of a string with store
          context like "''${./key}", a path in the store, also below a NixOS link like
          `/run/current-system`, or a path through an `environment.etc` entry, and
          remove such an entry, unless it makes the secrets dir or a dir above it,
          which other services read too. A file that a secrets tool like agenix makes
          at each boot is fine. A string with store context, a store path and an entry with a
          `text`, a Nix path or a store source put the setup key in the
          world-readable Nix store. While Orchard has no account, the key then lets
          anyone who reaches its web interface, also every local user, create the
          first admin account, and then change the mint's metadata and fees and
          rotate its keysets. If the key was in the store, use a new one unless you
          trust every local user. The 0.2.3 upgrade notes give other ways.
        '';
      }
      { assertion = cfg.user != mint.user && cfg.group != mint.group;
        message = "orchard must use a different user and group from cdk-mintd.";
      }
      { assertion = orchardPath != "/" && orchardPath != mintPath
          && !hasPrefix "${orchardPath}/" mintPath && !hasPrefix "${mintPath}/" orchardPath;
        message = "orchard and cdk-mintd data directories must not overlap.";
      }
    ];

    services.cdk-mintd = {
      enable = true;
      settings.mint_management_rpc = {
        enabled = true;
        address = rpcAddress;
        port = cfg.mintRpcPort;
        tls_dir = "${rpcTlsDir}/server";
        allow_insecure = false;
        allow_mint_quote_payment_override = false;
      };
    };

    systemd.tmpfiles.rules = [
      "d '${cfg.dataDir}' 0700 ${cfg.user} ${cfg.group} - -"
      # Replace rather than merge, just like the startup grant. The mint's `d`
      # rule preserves this ACL until tmpfiles reapplies it without a gap.
      "a '${mint.dataDir}' - - - - ${mintDirectoryAcl}"
    ];

    # Ephemeral local-only mTLS credentials for the CDK management RPC.
    # Neither service persists or pins these certs, and the CA key is discarded
    # immediately after signing both leaf certificates.
    systemd.services.orchard-rpc-tls = {
      description = "Generate ephemeral mTLS certificates for Orchard CDK management RPC";
      before = [ "cdk-mintd.service" "orchard.service" ];
      script = ''
        set -euo pipefail
        tmpDir=$(mktemp -d)
        trap 'rm -rf "$tmpDir"' EXIT
        ${openssl} req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
          -keyout "$tmpDir/ca.key" -out "$tmpDir/ca.pem" \
          -days 3650 -sha256 -subj /CN=orchard-rpc-ca \
          -addext 'basicConstraints=critical,CA:TRUE,pathlen:0' \
          -addext 'keyUsage=critical,keyCertSign'
        issue() {
          local role=$1 ext=$2 usage=$3
          ${openssl} genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -out "$tmpDir/$role.key"
          ${openssl} req -new -key "$tmpDir/$role.key" -subj /CN=localhost -out "$tmpDir/$role.csr"
          printf '%s\n' 'basicConstraints=critical,CA:FALSE' 'keyUsage=critical,digitalSignature' \
            "extendedKeyUsage=$usage" "$ext" > "$tmpDir/$role.ext"
          ${openssl} x509 -req -in "$tmpDir/$role.csr" \
            -CA "$tmpDir/ca.pem" -CAkey "$tmpDir/ca.key" \
            -set_serial "0x$(${openssl} rand -hex 16)" -days 3650 -sha256 \
            -extfile "$tmpDir/$role.ext" -out "$tmpDir/$role.pem"
        }
        issue server 'subjectAltName=IP:${rpcAddress}' serverAuth
        issue client 'subjectAltName=DNS:orchard' clientAuth
        install -d -o ${escapeShellArg mint.user} -g ${escapeShellArg mint.group} -m 0700 ${rpcTlsDir}/server
        install -o ${escapeShellArg mint.user} -g ${escapeShellArg mint.group} -m 0400 \
          "$tmpDir/ca.pem" "$tmpDir/server.pem" "$tmpDir/server.key" ${rpcTlsDir}/server/
        install -d -o ${escapeShellArg cfg.user} -g ${escapeShellArg cfg.group} -m 0700 ${rpcTlsDir}/client
        install -o ${escapeShellArg cfg.user} -g ${escapeShellArg cfg.group} -m 0400 \
          "$tmpDir/ca.pem" "$tmpDir/client.pem" "$tmpDir/client.key" ${rpcTlsDir}/client/
      '';
      serviceConfig = nbLib.defaultHardening // {
        Type = "oneshot";
        RemainAfterExit = true;
        RuntimeDirectory = "orchard-rpc-tls";
        RuntimeDirectoryMode = "0711";
        UMask = "0077";
        PrivateNetwork = true;
        RestrictAddressFamilies = "AF_UNIX";
        # Map real uids to assign server and client certs to their respective users.
        PrivateUsers = false;
        CapabilityBoundingSet = [ "CAP_CHOWN" "CAP_FOWNER" "CAP_DAC_OVERRIDE" ];
      };
    };

    systemd.services.orchard = {
      wantedBy = [ "multi-user.target" ];
      # Also the Tor SOCKS socket, so this connects to its port only while
      # systemd holds it
      bindsTo = [ "cdk-mintd.service" ] ++ torSocksUnits;
      requires = [ "orchard-rpc-tls.service" ];
      # So that a switch runs setup-secrets before this (not `requires`, see ./bitcoind.nix)
      wants = [ "nix-bitcoin-secrets.target" ];
      after = [ "cdk-mintd.service" "orchard-rpc-tls.service" "nix-bitcoin-secrets.target" ] ++ torSocksUnits;
      environment = {
        DATABASE_DIR = cfg.dataDir;
        MINT_TYPE = "cdk";
        MINT_API = "http://${mintHost}:${toString mint.port}";
        MINT_DATABASE = database;
        MINT_RPC_HOST = rpcAddress;
        MINT_RPC_PORT = toString cfg.mintRpcPort;
        MINT_RPC_MTLS = "true";
        MINT_RPC_KEY = "${rpcTlsDir}/client/client.key";
        MINT_RPC_CERT = "${rpcTlsDir}/client/client.pem";
        MINT_RPC_CA = "${rpcTlsDir}/client/ca.pem";
      } // optionalAttrs cfg.tor.proxy {
        TOR_PROXY_SERVER = "socks5h://${config.nix-bitcoin.torClientAddressWithPort}";
      } // (if useProxy then {
        SERVER_SOCKET = socketPath;
      } else {
        SERVER_HOST = cfg.address;
        SERVER_PORT = toString cfg.port;
      });
      script = ''
        SETUP_KEY=$(cat ${escapeShellArg cfg.setupKeyFile})
        export SETUP_KEY
        test -n "$SETUP_KEY"
        exec ${lib.getExe cfg.package}
      '';
      serviceConfig = nbLib.defaultHardening // nbLib.nodejs // {
        ExecStartPre = [
          # Leave PrivateUsers with `+` so the ACL can name Orchard's group,
          # then drop to the mint user before accessing mint-owned paths.
          (nbLib.rootScript "orchard-database-access" ''
            exec ${pkgs.util-linux}/bin/setpriv --reuid=${escapeShellArg mint.user} \
              --regid=${escapeShellArg mint.group} --clear-groups -- ${grantDatabaseAccess}
          '')
        ];
        SyslogIdentifier = "orchard";
        User = cfg.user;
        Group = cfg.group;
        SupplementaryGroups = [ databaseGroup ];
        UMask = "0077";
        ReadWritePaths = [ cfg.dataDir ];
        Restart = "on-failure";
        RestartSec = "10s";
      } // optionalAttrs useProxy {
        # Only Orchard's user can reach the socket. systemd removes it on stop.
        RuntimeDirectory = "orchard";
        RuntimeDirectoryMode = "0700";
      } // nbLib.allowedIPAddresses cfg.tor.enforce // optionalAttrs (cfg.tor.enforce && extraMintLoopback != []) {
        # A mint on another loopback address still needs direct HTTP access.
        IPAddressAllow = nbLib.allowLocalIPAddresses.IPAddressAllow ++ extraMintLoopback;
      };
    };

    systemd.services.cdk-mintd = {
      requires = [ "orchard-rpc-tls.service" ];
      after = [ "orchard-rpc-tls.service" ];
      serviceConfig.ExecStartPost = mkAfter [
        "-+${config.systemd.package}/bin/systemctl start --no-block --job-mode=ignore-requirements orchard.service"
      ];
    };

    users.users.${cfg.user} = { isSystemUser = true; inherit (cfg) group; };
    users.groups.${cfg.group} = {};
    users.groups.${databaseGroup} = {};

    nix-bitcoin.secrets = {
      orchard-setup-key = mkIf defaultSetupKey { inherit (cfg) user group; };
    };
    nix-bitcoin.generateSecretsCmds.orchard = optionalString defaultSetupKey ''
      makePasswordSecret orchard-setup-key
    '';
  };
}
