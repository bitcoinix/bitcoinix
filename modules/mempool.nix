{ config, lib, pkgs, ... }:

with lib;
let
  options.services = {
    mempool = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Enable Mempool, a fully featured Bitcoin visualizer, explorer, and API service.

          Note: With `electrumServer` set to `electrs` or `fulcrum`, Mempool
          enables `txindex` in bitcoind (this is a requirement).

          This module has two components:
          - A backend service (systemd service `mempool`)

          - An optional web interface run by nginx, defined by options `services.mempool.frontend.*`.
            The frontend is enabled by default when mempool is enabled.
            For details, see `services.mempool.frontend.enable`.
        '';
      };

      frontend = {
        enable = mkOption {
          type = types.bool;
          default = cfg.enable;
          description = ''
            Enable the mempool frontend (web interface).
            This starts a simple nginx instance, configured for local usage with
            settings similar to the `mempool/frontend` Docker image.

            IMPORTANT:
            If you want to expose the mempool frontend to the internet, you
            should create a custom nginx config that includes TLS, backend caching, rate limiting
            and performance tuning.
            For this task, reuse the config snippets from option `services.mempool.frontend.nginxConfig`.
            Historical example: https://github.com/fort-nix/nixbitcoin.org/blob/master/website/mempool.nix
            contains a mempool nginx config for public hosting from the predecessor project.
          '';
        };
        address = mkOption {
          type = nbLib.types.ipAddress;
          default = "127.0.0.1";
          description = "HTTP server address.";
        };
        port = mkOption {
          type = nbLib.types.nonZeroPort;
          default = 60845; # A random private port
          description = "HTTP server port.";
        };
        settings = mkOption {
          type = with types; attrsOf anything;
          default = {};
          example = {
            TESTNET_ENABLED = true;
            MEMPOOL_WEBSITE_URL = "mempool.mynode.org";
          };
          description = ''
            Mempool frontend settings.
            See here for available options:
            https://github.com/mempool/mempool/blob/master/frontend/src/app/services/state.service.ts
            (`interface Env` and `defaultEnv`)
          '';
        };
        staticContentRoot = mkOption {
          type = types.path;
          default = nbPkgs.mempool-frontend.withConfig cfg.frontend.settings;
          defaultText = "config.nix-bitcoin.pkgs.mempool-frontend";
          description = "
            Path of the static frontend content root.
          ";
        };
        nginxConfig = mkOption {
          readOnly = true;
          default = frontend.nginxConfig;
          defaultText = "(See source)";
          description = "
            An attrset of nginx config snippets for assembling a custom
            mempool nginx config.
            For details, see the source comments at the point of definition.
          ";
        };
      };

      address = mkOption {
        type = nbLib.types.ipAddress;
        default = "127.0.0.1";
        description = "Mempool backend address.";
      };
      port = mkOption {
        type = nbLib.types.nonZeroPort;
        default = 8999;
        description = "Mempool backend port.";
      };
      electrumServer = mkOption {
        type = types.enum [ "electrs" "fulcrum" "rbitcoin" ];
        default = "electrs";
        description = ''
          The Electrum server to use for fetching address information.

          Possible options:
          - electrs:
            Small database size, slow when querying new addresses.
          - fulcrum:
            Large database size, quickly serves arbitrary address queries.
          - rbitcoin:
            Use rbitcoin as the node (instead of bitcoind) and as the Electrum
            server. Mempool reads rbitcoin's RPC cookie instead of a password.
            Addresses with more than `services.rbitcoin.maxShCreates`
            outputs cannot be shown.

            WARNING: Mempool joins group `rbitcoinrpc` to read rbitcoin's
            RPC cookie, which is an administrative credential. With bitcoind,
            mempool only holds the `public` user, limited by an RPC whitelist.
            rbitcoin has no such restricted credential, so a compromised
            mempool backend can stop the node or invalidate blocks.
        '';
      };
      settings = mkOption {
        type = with types; attrsOf (attrsOf anything);
        example = {
          MEMPOOL = {
            POLL_RATE_MS = 3000;
            STDOUT_LOG_MIN_PRIORITY = "debug";
          };
          PRICE_DATA_SERVER = {
            CLEARNET_URL = "https://myserver.org/prices";
          };
        };
        description = ''
          Mempool backend settings.
          See here for available options:
          https://github.com/mempool/mempool/blob/master/backend/src/config.ts

          `CORE_RPC.PASSWORD` can't be set here because these settings are copied
          to the world-readable Nix store. mempool reads the password at startup from
          `bitcoin-rpcpassword-mempool` in the secrets dir (`nix-bitcoin.secretsDir`).
        '';
      };
      database = {
        name = mkOption {
          type = types.str;
          default = "mempool";
          description = "Database name.";
        };
      };
      package = mkOption {
        type = types.package;
        default = nbPkgs.mempool-backend;
        defaultText = "config.nix-bitcoin.pkgs.mempool-backend";
        description = "The package providing mempool binaries.";
      };
      user = mkOption {
        type = types.str;
        default = "mempool";
        description = "The user as which to run Mempool.";
      };
      group = mkOption {
        type = types.str;
        default = cfg.user;
        description = "The group as which to run Mempool.";
      };
      inherit (nbLib) tor;
    };

    # Internal read-only options used by `./nodeinfo.nix` and `./onion-services.nix`
    mempool-frontend = let
      inherit (nbLib) mkAlias;
    in {
      enable = mkAlias cfg.frontend.enable;
      address = mkAlias cfg.frontend.address;
      port = mkAlias cfg.frontend.port;
    };
  };

  cfg = config.services.mempool;
  nbLib = config.nix-bitcoin.lib;
  nbPkgs = config.nix-bitcoin.pkgs;
  secretsDir = config.nix-bitcoin.secretsDir;

  configFile = builtins.toFile "mempool-config" (builtins.toJSON cfg.settings);
  cacheDir = "/var/cache/mempool";

  inherit (config.services) bitcoind rbitcoin;

  useRbitcoin = cfg.electrumServer == "rbitcoin";
  cookiePublisher = "rbitcoin-rpc-cookie.service";

  # See the `services.nginx` definition further below below
  # on how to use these snippets.
  frontend.nginxConfig = {
    # This must be added to `services.nginx.commonHttpConfig` when
    # `mempool/location-static.conf` is used
    httpConfig = ''
      include ${nbPkgs.mempool-nginx-conf}/http-language.conf;
    '';

    # Config for static website content.
    # This should be added to `services.nginx.virtualHosts.<mempool server name>.extraConfig`.
    # Adapted from mempool/nginx-mempool.conf and mempool/production/nginx/location-redirects.conf
    staticContent = ''
      index index.html;

      # Send no cache validators and ignore If-Modified-Since: the ETag holds the Nix
      # store hash of the build, and Last-Modified the store's 1970 timestamp
      etag off;
      add_header Last-Modified "";
      if_modified_since off;
      add_header Cache-Control "public, no-transform";
      add_header Vary Accept-Language;
      add_header Vary Cookie;

      include ${nbPkgs.mempool-nginx-conf}/location-static.conf;

      # Redirect /api to /docs/api
      location = /api {
        return 308 https://$host/docs/api;
      }
      location = /api/ {
        return 308 https://$host/docs/api;
      }
    '';

    # Config for backend API.
    # This should be added to `services.nginx.virtualHosts.<mempool server name>.extraConfig`.
    # Adapted from mempool/nginx-mempool.conf and mempool/production/nginx/location-api.conf.
    proxyApi = let
      backend = "http://${nbLib.addressWithPort cfg.address cfg.port}";
    in ''
      location /api/ {
          proxy_pass ${backend}/api/v1/;
      }
      location /api/v1 {
          proxy_pass ${backend};
      }
      # Websocket API
      location /api/v1/ws {
          proxy_pass ${backend};

          # Websocket header settings
          proxy_set_header Upgrade $http_upgrade;
          proxy_set_header Connection "Upgrade";

          # Relevant settings from `recommendedProxyConfig` (nixos/nginx/default.nix)
          # (In the above api locations, these are inherited from the parent scope)
          proxy_set_header Host $host;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto $scheme;
      }
    '';
  };

in {
  inherit options;

  config = mkIf cfg.enable {
    assertions = [
      { assertion = cfg.settings.CORE_RPC.PASSWORD or null == null;
        message = ''
          `services.mempool.settings.CORE_RPC.PASSWORD` would be copied to the
          world-readable Nix store. Remove it. mempool reads the bitcoind RPC password
          from `${secretsDir}/bitcoin-rpcpassword-mempool` at startup. To use another
          password, e.g. for a remote bitcoind, save it to this file.
          See docs/configuration.md, "Secrets dir".
        '';
      }
      # mempool labels its blocks with the deployment's network
      { assertion = !useRbitcoin || rbitcoin.network == bitcoind.network;
        message = ''
          services.mempool with electrumServer = "rbitcoin" shows rbitcoin's chain as
          services.bitcoind.network (${bitcoind.network}), but services.rbitcoin.network
          is ${rbitcoin.network}. Unset services.rbitcoin.network, which defaults to
          services.bitcoind.network.
        '';
      }
    ];

    services.bitcoind = mkIf (!useRbitcoin) {
      txindex = true;
      # Its own user, see ./bitcoind-rpc-public-whitelist.nix
      rpc.users.mempool = {
        passwordHMACFromFile = true;
        # An empty public whitelist disables whitelisting, so it stays empty here too.
        # mempool's block indexer calls `gettxoutsetinfo` when bitcoind has
        # `coinstatsindex` enabled.
        rpcwhitelist = let public = bitcoind.rpc.users.public.rpcwhitelist; in
          optionals (public != []) (public ++ [ "gettxoutsetinfo" ]);
      };
    };
    services.electrs.enable = mkIf (cfg.electrumServer == "electrs" ) true;
    services.fulcrum.enable = mkIf (cfg.electrumServer == "fulcrum" ) true;
    services.rbitcoin = mkIf useRbitcoin {
      enable = true;
      rpc.enable = true;
      electrum.enable = true;
    };
    services.mysql = {
      enable = true;
      package = pkgs.mariadb;
      ensureDatabases = [ cfg.database.name ];
      # mempool connects over the unix socket
      settings.mysqld.bind-address = mkDefault "127.0.0.1";
      ensureUsers = [
        {
          name = cfg.user;
          ensurePermissions."${cfg.database.name}.*" = "ALL PRIVILEGES";
        }
      ];
    };

    # Use the packaged frontend on mainnet, whose defaults already match.
    services.mempool.frontend.settings = mkIf (bitcoind.network != "mainnet") {
      MAINNET_ENABLED = mkDefault false;
      REGTEST_ENABLED = mkIf (bitcoind.network == "regtest") (mkDefault true);
      SIGNET_ENABLED = mkIf (bitcoind.network == "signet") (mkDefault true);
      TESTNET4_ENABLED = mkIf (bitcoind.network == "testnet4") (mkDefault true);
      # Keep the selected network at / so the frontend uses the local /api and websocket routes.
      ROOT_NETWORK = mkDefault bitcoind.network;
    };

    # Available options:
    # https://github.com/mempool/mempool/blob/master/backend/src/config.ts
    services.mempool.settings = {
      MEMPOOL = {
        NETWORK = bitcoind.network;
        BACKEND = "electrum";
        HTTP_HOST = cfg.address;
        HTTP_PORT = cfg.port;
        CACHE_DIR = "${cacheDir}/cache";
        STDOUT_LOG_MIN_PRIORITY = mkDefault "info";
        AUTOMATIC_POOLS_UPDATE = true;
      };
      # rbitcoin regenerates its cookie on every start. Mempool re-reads the
      # cookie after an HTTP 401 only when it reads it from `COOKIE_PATH`,
      # so pass the path, not the contents.
      CORE_RPC = if useRbitcoin then {
        HOST = nbLib.address rbitcoin.rpc.address;
        PORT = rbitcoin.rpc.port;
        COOKIE = true;
        COOKIE_PATH = rbitcoin.rpc.cookieFile;
      } else {
        HOST = nbLib.address bitcoind.rpc.address;
        PORT = bitcoind.rpc.port;
        USERNAME = bitcoind.rpc.users.mempool.name;
        # Set at service start from the secret file, see `preStart`
        PASSWORD = null;
      };
      ELECTRUM = let
        server = if useRbitcoin then rbitcoin.electrum else config.services.${cfg.electrumServer};
      in {
        HOST = nbLib.address server.address;
        PORT = server.port;
        TLS_ENABLED = false;
      };
      DATABASE = {
        ENABLED = true;
        DATABASE = cfg.database.name;
        USERNAME = cfg.user;
        SOCKET = "/run/mysqld/mysqld.sock";
        PID_DIR = cacheDir;
      };
    } // optionalAttrs cfg.tor.proxy {
      # Use Tor for rate fetching and pool updating
      SOCKS5PROXY = {
        ENABLED = true;
        USE_ONION = true;
        HOST = nbLib.torClient.addr;
        PORT = nbLib.torClient.port;
      };
    };

    systemd.services.mempool = rec {
      # mempool reads rbitcoin's cookie once and keeps it, so it must not
      # outlive the publication: BindsTo stops it when `rbitcoin-rpc-cookie`
      # withdraws the cookie and exits, and WantedBy starts it again with
      # that unit. Not After: the cookie comes only once rbitcoin holds its
      # RPC port, after a restart once it has caught up, and a start job
      # ordered after it would hold up multi-user.target and
      # nixos-rebuild switch until then. The start script waits instead.
      wantedBy = [ "multi-user.target" ] ++ optional useRbitcoin cookiePublisher;
      bindsTo = optional useRbitcoin cookiePublisher;
      requires = [ "mysql.service" ];
      wants = [ "${cfg.electrumServer}.service" "nix-bitcoin-secrets.target" ];
      after = requires ++ wants;
      preStart = ''
        mkdir -p '${cacheDir}/cache'
        ${if useRbitcoin then ''
          # Cookie auth: the config holds no secret. Same mode as below.
          install -T -m 600 ${configFile} '${cacheDir}/config.json'
        '' else ''
          # jq reads the password from the file itself. A sed program would carry
          # the password in its argv, readable by every local user through
          # /proc/<pid>/cmdline while it runs. jq also escapes it as JSON.
          conf=$(${pkgs.jq}/bin/jq --rawfile pw '${secretsDir}/bitcoin-rpcpassword-mempool' \
            '.CORE_RPC.PASSWORD = ($pw | sub("\n+$"; ""))' ${configFile})
          # config.json holds mempool's RPC password. Replace it in one step with mode 600,
          # also when an earlier version left a file with laxer permissions.
          install -T -m 600 <(echo "$conf") '${cacheDir}/config.json'
        ''}
      '';
      environment.MEMPOOL_CONFIG_FILE = "${cacheDir}/config.json";
      # Outside production mode, Express error pages show stack traces with /nix/store paths
      environment.NODE_ENV = "production";
      serviceConfig = nbLib.defaultHardening // {
        ExecStart = if useRbitcoin then nbLib.script "mempool-start" ''
          # The cookie exists only while rbitcoin holds its RPC port, see above
          if [[ ! -e '${rbitcoin.rpc.cookieFile}' ]]; then
            echo "Waiting for rbitcoin's RPC cookie at ${rbitcoin.rpc.cookieFile}"
            until [[ -e '${rbitcoin.rpc.cookieFile}' ]]; do sleep 5; done
          fi
          exec ${cfg.package}/bin/mempool-backend
        '' else "${cfg.package}/bin/mempool-backend";
        CacheDirectory = "mempool";
        CacheDirectoryMode = "770";
        # Show "mempool" instead of "node" in the journal
        SyslogIdentifier = "mempool";
        User = cfg.user;
        Restart = "on-failure";
        RestartSec = "10s";
      } // nbLib.allowedIPAddresses cfg.tor.enforce
        // nbLib.nodejs;
    };

    services.nginx = mkIf cfg.frontend.enable {
      enable = true;
      enableReload = true;
      recommendedBrotliSettings = true;
      recommendedGzipSettings = true;
      recommendedOptimisation = true;
      recommendedProxySettings = true;
      recommendedTlsSettings = true;
      commonHttpConfig = frontend.nginxConfig.httpConfig;
      virtualHosts."mempool" = {
        serverName = "_";
        listen = [ { addr = nbLib.bracketIPv6 cfg.frontend.address; port = cfg.frontend.port; } ];
        root = cfg.frontend.staticContentRoot;
        extraConfig =
          frontend.nginxConfig.staticContent +
          frontend.nginxConfig.proxyApi;
      };
    };

    users.users.${cfg.user} = {
      isSystemUser = true;
      inherit (cfg) group;
      # Read rbitcoin's RPC cookie
      extraGroups = optional useRbitcoin "rbitcoinrpc";
    };
    users.groups.${cfg.group} = {};

    nix-bitcoin.secrets = mkIf (!useRbitcoin) {
      bitcoin-rpcpassword-mempool = {
        inherit (bitcoind) user;
        inherit (cfg) group;
      };
      bitcoin-HMAC-mempool.user = bitcoind.user;
    };
    nix-bitcoin.generateSecretsCmds.mempool = mkIf (!useRbitcoin) ''
      makeBitcoinRPCPassword mempool
    '';
  };
}
