{ config, lib, pkgs, ... }:

with lib;
let
  options.services.clightning = {
    enable = mkEnableOption "Core Lightning (CLN), a specification compliant Lightning Network implementation in C";
    address = mkOption {
      type = nbLib.types.ipAddress;
      default = "127.0.0.1";
      description = "Address to listen for peer connections.";
    };
    port = mkOption {
      type = nbLib.types.nonZeroPort;
      default = 9735;
      description = "Port to listen for peer connections.";
    };
    proxy = mkOption {
      type = with nbLib.types; nullOr ipAddressWithPort;
      default = if cfg.tor.proxy then config.nix-bitcoin.torClientAddressWithPort else null;
      description = ''
        Socks proxy for connecting to Tor nodes (or for all connections if option always-use-proxy is set).
      '';
    };
    always-use-proxy = mkOption {
      type = types.bool;
      default = cfg.tor.proxy;
      description = ''
        Always use the proxy, even to connect to normal IP addresses.
        You can still connect to Unix domain sockets manually.
        This also disables all DNS lookups, to avoid leaking address information.
      '';
    };
    dataDir = mkOption {
      type = types.path;
      # A path literal in a string would copy the data dir into the Nix store
      apply = toString;
      default = "/var/lib/clightning";
      description = "The data directory for Core Lightning.";
    };
    networkDir = mkOption {
      readOnly = true;
      default = "${cfg.dataDir}/${network}";
      description = "The network data directory.";
    };
    wallet = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "sqlite3:///var/lib/clightning/bitcoin/lightningd.sqlite3";
      description = ''
        Wallet data scheme (sqlite3 or postgres) and location/connection
        parameters, as fully qualified data source name.

        This value is written to the world-readable Nix store. Any local user
        can read it, so don't put a password in it.
      '';
    };
    useBcliPlugin = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Use bitcoind (via plugin `bcli`) for getting block data.
        This option is disabled by plugins that use other sources for
        fetching block data, like `trustedcoin`.
      '';
    };
    extraConfig = mkOption {
      type = types.lines;
      default = "";
      example = ''
        alias=mynode
      '';
      description = ''
        Extra lines appended to the configuration file.

        ${nbLib.extraConfigDescription}

        See all available options at
        https://github.com/ElementsProject/lightning/blob/master/doc/lightningd-config.5.md
        or by running {command}`lightningd --help`.
      '';
    };
    pluginsConfig = mkOption {
      internal = true;
      type = types.lines;
      default = "";
      description = ''
        Configuration lines added by the plugin modules.
        Rendered before `extraConfig`, so that user settings take precedence.
      '';
    };
    user = mkOption {
      type = types.str;
      default = "clightning";
      description = "The user as which to run Core Lightning.";
    };
    group = mkOption {
      type = types.str;
      default = cfg.user;
      description = "The group as which to run Core Lightning.";
    };
    package = mkOption {
      type = types.package;
      default = nbPkgs.clightning;
      defaultText = "config.nix-bitcoin.pkgs.clightning";
      description = "The package providing Core Lightning binaries.";
    };
    cli = mkOption {
      readOnly = true;
      # Read only a Nix store config and open the RPC socket without following
      # symlinks, so a compromised clightning user can't point the operator's
      # lightning-cli at arbitrary files or Unix sockets via config `include` or
      # `rpc-file` or a symlinked `lightning-rpc`.
      # Root still runs it as the clightning user.
      default = pkgs.writers.writeBashBin "lightning-cli" ''
        exec ${nbLib.runAsUserIfRoot cfg.user} ${cliHelper}/bin/lightning-cli-helper \
          ${escapeShellArg "${cfg.package}/bin/lightning-cli"} \
          ${escapeShellArg "${cliConfigFile}"} \
          ${escapeShellArg cfg.user} \
          ${escapeShellArg cleanDataDir} \
          ${escapeShellArg network} \
          -- "$@"
      '';
      defaultText = "(See source)";
      description = "Binary to connect with the Core Lightning instance.";
    };
    getPublicAddressCmd = mkOption {
      type = types.str;
      default = "";
      description = ''
        Bash expression which outputs the public service address to announce to peers.
        If left empty, no address is announced.
        The service fails to start when the command fails or prints nothing.
      '';
    };
    inherit (nbLib) tor;
  };

  cfg = config.services.clightning;
  nbLib = config.nix-bitcoin.lib;
  torSocksUnits = nbLib.torSocksUnitsFor cfg.proxy;
  nbPkgs = config.nix-bitcoin.pkgs;

  inherit (config.services) bitcoind;

  network = nbLib.networkName { mainnet = "bitcoin"; };
  cleanDataDir = let
    strip = s: if s != "/" && hasSuffix "/" s then strip (removeSuffix "/" s) else s;
  in strip (toString cfg.dataDir);
  # Holds only what lightning-cli needs, so `--conf` skips both `<dataDir>/config`
  # and `<dataDir>/<network>/config`, which the clightning user can write.
  cliConfigFile = pkgs.writeText "lightning-cli.conf" ''
    network=${network}
    lightning-dir=${cleanDataDir}
    rpc-file=lightning-rpc
  '';
  cliHelper = pkgs.writeCBin "lightning-cli-helper" (readFile ./clightning/cli-helper.c);
  configFile = pkgs.writeText "config" ''
    network=${network}
    ${optionalString (!cfg.useBcliPlugin) "disable-plugin=bcli"}
    ${optionalString (cfg.proxy != null) "proxy=${cfg.proxy}"}
    always-use-proxy=${boolToString cfg.always-use-proxy}
    bind-addr=${nbLib.bindAddressWithPort cfg.address cfg.port}
    bitcoin-rpcconnect=${nbLib.address bitcoind.rpc.address}
    bitcoin-rpcport=${toString bitcoind.rpc.port}
    bitcoin-rpcuser=${bitcoind.rpc.users.clightning.name}
    rpc-file-mode=0660
    log-timestamps=false
    ${optionalString (cfg.wallet != null) "wallet=${cfg.wallet}"}
    ${cfg.pluginsConfig}
    ${cfg.extraConfig}
  '';

  # If a public clightning onion service is enabled, use the onion port as the public port.
  # Other mappings may come before the one to the peer port, so pick that one, or the
  # first one if none matches. A mapping without a target forwards to its own port.
  publicPort = if (config.nix-bitcoin.onionServices.clightning.enable or false)
                  && config.nix-bitcoin.onionServices.clightning.public
               then
                 (let mappings = config.services.tor.relay.onionServices.clightning.map; in
                   findFirst (mapping: (mapping.target.port or mapping.port) == cfg.port)
                     (head mappings) mappings).port
               else
                 cfg.port;
in {
  inherit options;

  config = mkIf cfg.enable {
    warnings = optional (cfg.extraConfig != "")
      (nbLib.extraConfigWarning "services.clightning.extraConfig");

    services.bitcoind = {
      enable = true;
      # Increase rpc thread count due to reports that lightning implementations fail
      # under high bitcoind rpc load
      rpc.threads = 16;
      # Its own user, see ./bitcoind-rpc-public-whitelist.nix
      rpc.users.clightning = {
        passwordHMACFromFile = true;
        # An empty public whitelist disables whitelisting, so it stays empty here too.
        # bcli falls back to fetching a block from peers when `getblock` fails,
        # e.g. on a pruned node.
        rpcwhitelist = let public = bitcoind.rpc.users.public.rpcwhitelist; in
          optionals (public != []) (public ++ optional cfg.useBcliPlugin "getblockfrompeer");
      };
    };

    environment.systemPackages = [ cfg.package (hiPrio cfg.cli) ];

    # Group members need to pass through this dir to reach the RPC socket, but
    # they must not write it. Write access lets them swap `config` between
    # `preStart` and lightningd reading it, or replace the network dir. Then
    # they can run code as the clightning user or plant their own `hsm_secret`.
    systemd.tmpfiles.rules = [
      "d '${cfg.dataDir}' 0750 ${cfg.user} ${cfg.group} - -"
    ];

    systemd.services.clightning = {
      path  = [ config.nix-bitcoin.pkgs.bitcoind ];
      # `wantedBy` bitcoind: a deploy that changes the bitcoind unit stops and
      # starts bitcoind. `requires` propagates the stop to this unit, and on
      # production nodes the unit stayed down after such a switch. Being wanted
      # by bitcoind ties this unit's start to bitcoind's own start job, ordered
      # after it. `requires` stays so that an explicit `systemctl stop bitcoind`
      # keeps every dependent down, with no restart that could pull bitcoind
      # back up.
      wantedBy = [ "multi-user.target" "bitcoind.service" ];
      requires = [ "bitcoind.service" ];
      # Connect to the Tor SOCKS port only while systemd holds it
      bindsTo = torSocksUnits;
      # So that a switch runs setup-secrets before this (not `requires`, see ./bitcoind.nix)
      wants = [ "nix-bitcoin-secrets.target" ];
      after = [ "bitcoind.service" "nix-bitcoin-secrets.target" ] ++ torSocksUnits;
      preStart = ''
        # Remove an existing socket so that `postStart` can detect when when a new
        # socket has been created and clightning is ready to accept RPC connections.
        # This will no longer be needed when clightning supports systemd startup notifications.
        rm -f '${cfg.networkDir}/lightning-rpc'

        # Build the whole config first, then replace the file in one step.
        # Older versions let group members write the data dir, so `config` can
        # be a symlink or a file that one of them owns. A redirect into it would
        # follow the symlink or reuse the file.
        ${optionalString (cfg.getPublicAddressCmd != "")
          (nbLib.readPublicAddress "clightning" cfg.getPublicAddressCmd)}
        conf=$(
          cat '${configFile}'
          echo "bitcoin-rpcpassword=$(cat '${config.nix-bitcoin.secretsDir}/bitcoin-rpcpassword-clightning')"
          ${optionalString (cfg.getPublicAddressCmd != "") ''
            echo "announce-addr=$publicAddress:${toString publicPort}"
          ''}
        )
        install -T -m 640 <(echo "$conf") '${cfg.dataDir}/config'
      '';
      serviceConfig = nbLib.defaultHardening // {
        ExecStart = "${cfg.package}/bin/lightningd --lightning-dir=\"${cfg.dataDir}\"";
        User = cfg.user;
        Restart = "on-failure";
        RestartSec = "10s";
        ReadWritePaths = [ cfg.dataDir ];
        # DB upgrades or recovery after a crash can take a while
        TimeoutStartSec = "10m";
      } // nbLib.allowedIPAddresses cfg.tor.enforce;

      # Wait until the rpc socket appears
      postStart = ''
        while [[ ! -e '${cfg.networkDir}/lightning-rpc' ]]; do
            sleep 0.1
        done
        # Needed to enable lightning-cli for users with group 'clightning'
        chmod g+x '${cfg.networkDir}'
      '';
    };

    users.users.${cfg.user} = {
      isSystemUser = true;
      inherit (cfg) group;
    };
    users.groups.${cfg.group} = {};
    nix-bitcoin.operator.groups = [ cfg.group ];

    nix-bitcoin.secrets = {
      bitcoin-rpcpassword-clightning = {
        inherit (bitcoind) user;
        inherit (cfg) group;
      };
      bitcoin-HMAC-clightning.user = bitcoind.user;
    };
    nix-bitcoin.generateSecretsCmds.clightning = ''
      makeBitcoinRPCPassword clightning
    '';
  };
}
