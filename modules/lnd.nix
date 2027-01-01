{ config, lib, pkgs, ... }:

with lib;
let
  options.services.lnd = {
    enable = mkEnableOption "Lightning Network daemon, a Lightning Network implementation in Go";
    address = mkOption {
      type = nbLib.types.ipAddress;
      default = "127.0.0.1";
      description = "Address to listen for peer connections";
    };
    port = mkOption {
      type = nbLib.types.nonZeroPort;
      default = 9735;
      description = "Port to listen for peer connections";
    };
    rpcAddress = mkOption {
      # The type error may fire before NixOS prints the 0.2.1 migration notice,
      # so carry the migration hint in the type note (same pattern as clnrest).
      type = with nbLib.types; withNote
        "empty values are not allowed; omit to use 127.0.0.1, or set :: (IPv6-only) or 0.0.0.0 (IPv4-only) and include it in certificate subject alternative names — see docs/upgrading/0.2.1.md#empty-lnd-rpc-host"
        host;
      default = "127.0.0.1";
      description = "Address to listen for RPC connections. Use a numeric IP address or a host name without a port. IPv6 addresses may be given with or without brackets.";
    };
    rpcPort = mkOption {
      type = nbLib.types.nonZeroPort;
      default = 10009;
      description = "Port to listen for gRPC connections.";
    };
    rpcEndpoint = mkOption {
      type = nbLib.types.hostWithPort;
      internal = true;
      readOnly = true;
      # Use the address in the TLS certificate, including wildcard addresses.
      default = nbLib.bindAddressWithPort cfg.rpcAddress cfg.rpcPort;
    };
    restAddress = mkOption {
      type = nbLib.types.ipAddress;
      default = "127.0.0.1";
      description = "Address to listen for REST connections.";
    };
    restPort = mkOption {
      type = nbLib.types.nonZeroPort;
      default = 8080;
      description = "Port to listen for REST connections.";
    };
    restSocket = mkOption {
      type = types.nullOr types.path;
      default = null;
      internal = true;
      description = ''
        A Unix socket where lnd also serves REST.
        `services.lnd.lndconnect.onion` sets it and manages the socket.
      '';
    };
    dataDir = mkOption {
      type = types.path;
      # A path literal in a string would copy the data dir into the Nix store
      apply = toString;
      default = "/var/lib/lnd";
      description = "The data directory for LND.";
    };
    networkDir = mkOption {
      readOnly = true;
      default = "${cfg.dataDir}/chain/bitcoin/${bitcoind.network}";
      description = "The network data directory.";
    };
    tor-socks = mkOption {
      type = with nbLib.types; nullOr ipAddressWithPort;
      default = if cfg.tor.proxy then config.nix-bitcoin.torClientAddressWithPort else null;
      description = "Socks proxy for connecting to Tor nodes";
    };
    certificate = {
      extraIPs = mkOption {
        type = with nbLib.types; listOf ipAddress;
        default = [];
        example = [ "60.100.0.1" ];
        description = ''
          Extra `subjectAltName` IPs added to the certificate.
          This works the same as lnd option {option}`tlsextraip`.
          A numeric RPC listener address is included automatically.
          Use {option}`services.lnd.certificate.extraDomains` for DNS names.
        '';
      };
      extraDomains = mkOption {
        type = with types; listOf str;
        default = [];
        example = [ "example.com" ];
        description = ''
          Extra `subjectAltName` domain names added to the certificate.
          This works the same as lnd option {option}`tlsextradomain`.
          An RPC listener host name is included automatically.
        '';
      };
    };
    extraConfig = mkOption {
      type = types.lines;
      default = "";
      example = ''
        autopilot.active=1
      '';
      description = ''
        Extra lines appended to {file}`lnd.conf`.

        ${nbLib.extraConfigDescription}

        See here for all available options:
        https://github.com/lightningnetwork/lnd/blob/master/sample-lnd.conf
      '';
    };
    package = mkOption {
      type = types.package;
      default = config.nix-bitcoin.pkgs.lnd;
      defaultText = "config.nix-bitcoin.pkgs.lnd";
      description = "The package providing lnd binaries.";
    };
    cli = mkOption {
      default = pkgs.writers.writeBashBin "lncli"
        # Switch user because lnd makes datadir contents readable by user only
        ''
          exec ${runAsUser} ${cfg.user} ${cfg.package}/bin/lncli \
            --rpcserver ${escapeShellArg cfg.rpcEndpoint} \
            --tlscertpath '${cfg.certPath}' \
            --macaroonpath '${networkDir}/admin.macaroon' "$@"
        '';
      defaultText = "(See source)";
      description = "Binary to connect with the lnd instance.";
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
    user = mkOption {
      type = types.str;
      default = "lnd";
      description = "The user as which to run LND.";
    };
    group = mkOption {
      type = types.str;
      default = cfg.user;
      description = "The group as which to run LND.";
    };
    certPath = mkOption {
      readOnly = true;
      default = "${secretsDir}/lnd-cert";
      description = "LND TLS certificate path.";
    };
    inherit (nbLib) tor;
  };

  cfg = config.services.lnd;
  nbLib = config.nix-bitcoin.lib;
  # With `tor.active` and no `tor.socks`, lnd uses Tor's default port.
  # Without the units, this doesn't read `tor-socks`, whose default throws
  # while Tor doesn't listen on its SOCKS port.
  torSocksUnits = if config.nix-bitcoin.torSocksUnits == [] then []
    else if cfg.tor-socks != null then nbLib.torSocksUnitsFor cfg.tor-socks
    else optionals cfg.tor.proxy config.nix-bitcoin.torSocksUnits;
  secretsDir = config.nix-bitcoin.secretsDir;
  runAsUser = config.nix-bitcoin.runAsUserCmd;
  lndinit = "${config.nix-bitcoin.pkgs.lndinit}/bin/lndinit";

  bitcoind = config.services.bitcoind;

  bitcoindRpcAddress = nbLib.connectAddress bitcoind.rpc.address;
  inherit (cfg) networkDir;
  # Matches the addresses that lnd's ZMQ client (lightninglabs/gozmq) parses.
  # It reads the host up to the first colon, so it can't use an IPv6 address,
  # with or without brackets.
  zmqAddressPattern = "((tcp|unix|ipc)://)?[^:]*(:[0-9]*)?";
  restListeners = [ (nbLib.bindAddressWithPort cfg.restAddress cfg.restPort) ]
    ++ optional (cfg.restSocket != null) "unix://${cfg.restSocket}";
  configFile = pkgs.writeText "lnd.conf" ''
    datadir=${cfg.dataDir}
    tlscertpath=${cfg.certPath}
    tlskeypath=${secretsDir}/lnd-key

    # We're logging via journald
    logging.file.disable=1
    logging.console.no-timestamps=1

    listen=${nbLib.bindAddressWithPort cfg.address cfg.port}
    rpclisten=${cfg.rpcEndpoint}
    ${concatMapStringsSep "\n" (address: "restlisten=${address}") restListeners}

    bitcoin.${bitcoind.network}=1
    bitcoin.node=bitcoind

    ${optionalString cfg.tor.proxy "tor.active=true"}
    ${optionalString (cfg.tor-socks != null) "tor.socks=${cfg.tor-socks}"}

    bitcoind.rpchost=${bitcoindRpcAddress}:${toString bitcoind.rpc.port}
    bitcoind.rpcuser=${bitcoind.rpc.users.public.name}
    bitcoind.zmqpubrawblock=${zmqHandleSpecialAddress bitcoind.zmqpubrawblock}
    bitcoind.zmqpubrawtx=${zmqHandleSpecialAddress bitcoind.zmqpubrawtx}

    wallet-unlock-password-file=${secretsDir}/lnd-wallet-password

    ${cfg.extraConfig}
  '';

  zmqHandleSpecialAddress = builtins.replaceStrings [ "0.0.0.0" ] [ "127.0.0.1" ];

  # lnd reads its cert only at start. setup-secrets replaces a missing or broken
  # cert, and a deployment can copy in another one. So record the cert that lnd
  # starts with, and restart lnd after setup-secrets when the cert differs.
  # Only root can write the record, and lnd can't write to /run.
  startedCertRecord = "/run/lnd-started-cert.sha256";
  # Runs as root before lnd reads its cert. A cert that changes in between
  # causes an extra restart, never a missed one.
  recordStartedCert = nbLib.rootScript "lnd-record-started-cert" ''
    # No stale record when this fails
    ${pkgs.coreutils}/bin/rm -f '${startedCertRecord}'
    umask 077
    ${pkgs.coreutils}/bin/sha256sum < '${cfg.certPath}' > '${startedCertRecord}.tmp'
    ${pkgs.coreutils}/bin/mv -fT '${startedCertRecord}.tmp' '${startedCertRecord}'
  '';
  # Runs as root after each successful run of setup-secrets, so it also
  # catches a cert that an earlier, failed run replaced.
  restartOnNewCert = let
    systemctl = "${config.systemd.package}/bin/systemctl";
  in nbLib.rootScript "lnd-restart-on-new-cert" ''
    # Without a record, lnd hasn't started with this hook yet: the deployment
    # that adds the hook restarts lnd anyway. Or recording failed, and lnd
    # keeps its cert until its next start.
    [[ -e '${startedCertRecord}' ]] || exit 0
    # A failed read counts as another cert
    if [[ $(${pkgs.coreutils}/bin/sha256sum < '${cfg.certPath}') != "$(<'${startedCertRecord}')" ]]; then
      echo "lnd's cert differs from the cert that lnd started with. Restart lnd."
      # Only if lnd runs. `--job-mode=fail`: don't replace a queued stop of lnd.
      ${systemctl} try-restart --no-block --job-mode=fail lnd.service
    fi
  '';

  # lnd adds port 9735 to an external address without a port, but a public
  # onion service forwards its own port. Custom addresses stay as they are,
  # because they may carry a port of their own.
  onionPortSuffix = optionalString
    ((config.nix-bitcoin.onionServices.lnd.enable or false)
      && config.nix-bitcoin.onionServices.lnd.public
      && onionPeerMapping != null)
    ":${toString onionPeerMapping.port}";
  # The onion mapping to lnd's peer port. Other mappings may come first.
  # A mapping without a target forwards to its own port.
  onionPeerMapping = findFirst (mapping: (mapping.target.port or mapping.port) == cfg.port) null
    (config.services.tor.relay.onionServices.lnd.map or []);
in {

  inherit options;

  config = mkIf cfg.enable {
    warnings = optional (cfg.extraConfig != "")
      (nbLib.extraConfigWarning "services.lnd.extraConfig");

    assertions = [
      # TODO-EXTERNAL: Recheck the --network choices in lndinit's cmd_init_wallet.go.
      { assertion = elem bitcoind.network [ "mainnet" "regtest" ];
        message = "services.lnd cannot use ${bitcoind.network}: lndinit does not support wallet initialization on this network.";
      }
      # With `tor.active` and no `tor.socks`, lnd connects to localhost:9050,
      # whether or not Tor listens there. The default of `tor-socks` throws
      # while Tor doesn't listen on its SOCKS port, which is reported elsewhere.
      { assertion = !cfg.tor.proxy || (builtins.tryEval cfg.tor-socks).value != null;
        message = ''
          services.lnd.tor.proxy is enabled and services.lnd.tor-socks is null, so lnd
          would use its default SOCKS proxy localhost:9050, which isn't necessarily
          Tor's SOCKS port. Remove the null setting to use Tor's SOCKS port, or set
          services.lnd.tor-socks to the proxy, such as "127.0.0.1:9050".
        '';
      }
      { assertion =
          !(config.services ? clightning)
          || !config.services.clightning.enable
          || config.services.clightning.port != cfg.port;
        message = ''
          LND and clightning can't both bind to lightning port 9735. Either
          disable LND/clightning or change services.clightning.port or
          services.lnd.port to a port other than 9735.
        '';
      }
      { assertion = all (address: isString address && builtins.match zmqAddressPattern address != null)
          [ bitcoind.zmqpubrawblock bitcoind.zmqpubrawtx ];
        message = ''
          lnd's ZMQ client can't use an IPv6 address. Set
          services.bitcoind.zmqpubrawblock and zmqpubrawtx to IPv4 addresses,
          like tcp://127.0.0.1:28332 and tcp://127.0.0.1:28333 for bitcoind on
          this node.
        '';
      }
    ];

    services.bitcoind = {
      enable = true;

      # Increase rpc thread count due to reports that lightning implementations fail
      # under high bitcoind rpc load
      rpc.threads = 16;

      zmqpubrawblock = mkDefault "tcp://${bitcoindRpcAddress}:28332";
      zmqpubrawtx = mkDefault "tcp://${bitcoindRpcAddress}:28333";
    };

    environment.systemPackages = [ cfg.package (hiPrio cfg.cli) ];

    systemd.tmpfiles.rules = [
      "d '${cfg.dataDir}' 0770 ${cfg.user} ${cfg.group} - -"
    ];

    # The base certificate already contains localhost and 127.0.0.1.
    services.lnd.certificate = {
      extraIPs = mkIf (nbLib.isIPAddress cfg.rpcAddress && cfg.rpcAddress != "127.0.0.1") [ cfg.rpcAddress ];
      extraDomains = let name = removeSuffix "." cfg.rpcAddress; in
        mkIf (!nbLib.isIPAddress cfg.rpcAddress && name != "localhost") [ name ];
    };

    systemd.services.lnd = {
      # `wantedBy` bitcoind: a deploy that changes the bitcoind unit stops and
      # starts bitcoind. `requires` propagates the stop to this unit, and on
      # production nodes the unit stayed down after such a switch. Being wanted
      # by bitcoind ties this unit's start to bitcoind's own start job, ordered
      # after it. `requires` stays so that an explicit `systemctl stop bitcoind`
      # keeps every dependent down, with no restart that could pull bitcoind
      # back up.
      wantedBy = [ "multi-user.target" "bitcoind.service" ];
      requires = [ "bitcoind.service" ];
      # A switch starts units one at a time. With only `after`, lnd can start
      # before setup-secrets gets a start job, and read the old cert. Like
      # bitcoind, want the secrets target, so that lnd's start pulls in
      # setup-secrets and waits for it.
      wants = [ "nix-bitcoin-secrets.target" ];
      # Connect to the Tor SOCKS port only while systemd holds it
      bindsTo = torSocksUnits;
      after = [ "bitcoind.service" "nix-bitcoin-secrets.target" ] ++ torSocksUnits;
      # lnd reads its cert only at start. setup-secrets makes a new cert when
      # the alt names change, so restart lnd then.
      restartTriggers = [ (nbLib.mkCertExtraAltNames cfg.certificate) ];
      # Go 1.24 and later open every listener as Multipath TCP when the kernel
      # supports it, so lnd's P2P, RPC and REST ports become MPTCP sockets
      # without lnd asking for it. MPTCP adds kernel attack surface on the
      # public P2P port: the exploit published for CVE-2026-98432 goes through
      # an MPTCP listener. lnd does not need MPTCP, so turn it off in the Go
      # runtime; the sockets fall back to plain TCP.
      environment.GODEBUG = "multipathtcp=0";
      preStart = ''
        ${optionalString (cfg.getPublicAddressCmd != "")
          (nbLib.readPublicAddress "lnd" cfg.getPublicAddressCmd)}
        conf=$(
          cat ${configFile}
          echo "bitcoind.rpcpass=$(cat ${secretsDir}/bitcoin-rpcpassword-public)"
          ${optionalString (cfg.getPublicAddressCmd != "") ''
            echo "externalip=$publicAddress${onionPortSuffix}"
          ''}
        )
        install -T -m 600 <(echo "$conf") '${cfg.dataDir}/lnd.conf'

        wallet='${networkDir}/wallet.db'
        if [[ -e $wallet || -L $wallet ]]; then
          # Never create a wallet in place of an entry that might lead to the
          # real one, such as a symlink to a moved or unmounted wallet
          if [[ ! -f $wallet ]]; then
            echo "Error: The lnd wallet '$wallet' isn't a regular file, or is a symlink" \
                 "to a missing file. Restore the wallet, or remove the entry if lnd" \
                 "never ran a wallet from it." >&2
            exit 1
          fi
        else
          seed='${cfg.dataDir}/lnd-seed-mnemonic'
          graphDir='${cfg.dataDir}/graph/${bitcoind.network}'

          # Like lnd, create missing dirs only accessible to lnd. A dir that lnd
          # can't access, or a symlink to a missing dir, would hide an existing
          # wallet or channel data.
          if ! (umask 077 && mkdir -p '${networkDir}' "$graphDir") ||
             [[ ! -x '${networkDir}' || ! -x $graphDir ]]; then
            echo "Error: lnd can't access '${networkDir}' or '$graphDir'." \
                 "Fix the permissions or the mount." >&2
            exit 1
          fi

          if [[ ! -e $seed && ! -L $seed ]]; then
            # Channel data of a lost wallet: a wallet from a new seed can't use it
            for channelData in "$graphDir"/channel.{db,sqlite} '${networkDir}/channel.backup'; do
              if [[ -e $channelData || -L $channelData ]]; then
                echo "Error: lnd has no wallet and no seed, but '$channelData' exists." \
                     "A new wallet can't use it. To recover the channels or start anew," \
                     "see docs/upgrading/0.2.3.md." >&2
                exit 1
              fi
            done

            echo "Create lnd seed"
            seedTmp=$(mktemp -- "$seed.XXXXXX")
            if ! ${lndinit} gen-seed > "$seedTmp"; then
              rm -f -- "$seedTmp"
              exit 1
            fi
            chmod 400 "$seedTmp"
            # The seed must be on disk before a wallet is created from it
            sync "$seedTmp"
            mv -fT -- "$seedTmp" "$seed"
            sync '${cfg.dataDir}'
          elif [[ ! -s $seed ]]; then
            # A missing wallet.db doesn't prove that no wallet ran from this seed,
            # for example with a restored channel state. So never replace it.
            echo "Error: The lnd seed file '$seed' is empty or a symlink to a missing file." \
                 "If lnd never ran a wallet from it, delete it to create a new seed." \
                 "Otherwise, restore it from a backup." >&2
            exit 1
          fi

          echo "Create lnd wallet"
          # Create the wallet in a temp dir and move it into place after success.
          # A partial wallet.db would skip wallet creation on every later start.
          walletTmp=$(mktemp -d -- '${networkDir}/wallet-init.XXXXXX')
          if ! ${lndinit} -v init-wallet \
               --network=${bitcoind.network} \
               --file.seed="$seed" \
               --file.wallet-password='${secretsDir}/lnd-wallet-password' \
               --init-file.output-wallet-dir="$walletTmp"; then
            rm -rf -- "$walletTmp"
            exit 1
          fi
          sync "$walletTmp/wallet.db"
          mv -fT -- "$walletTmp/wallet.db" "$wallet"
          sync '${networkDir}'
          rmdir "$walletTmp"
        fi
      '';
      serviceConfig = nbLib.defaultHardening // {
        Type = "notify";
        # `-`: lnd starts also when this fails
        ExecStartPre = optional config.nix-bitcoin.setupSecrets "-${recordStartedCert}";
        ExecStart = "${cfg.package}/bin/lnd --configfile='${cfg.dataDir}/lnd.conf'";
        User = cfg.user;
        TimeoutSec = "15min";
        # `always`, not `on-failure`: when bitcoind stays unreachable, lnd's
        # chain backend health check gives up and lnd shuts down cleanly with
        # exit status 0. `on-failure` then left lnd down after bitcoind came
        # back. `systemctl stop lnd` still stops lnd for good, because an
        # explicit stop never triggers `Restart=`.
        Restart = "always";
        RestartSec = "10s";
        ReadWritePaths = [ cfg.dataDir ];
      } // nbLib.allowedIPAddresses cfg.tor.enforce;
    };

    # `-`: a failure here doesn't fail setup-secrets, which would keep the
    # secrets from all services. `--no-block` in the hook: lnd starts after
    # the secrets target.
    systemd.services.setup-secrets = mkIf config.nix-bitcoin.setupSecrets {
      serviceConfig.ExecStartPost = [ "-${restartOnNewCert}" ];
    };

    users.users.${cfg.user} = {
      isSystemUser = true;
      inherit (cfg) group;
      extraGroups = [ "bitcoinrpc-public" ];
      home = cfg.dataDir; # lnd creates .lnd dir in HOME
    };
    users.groups.${cfg.group} = {};
    nix-bitcoin.operator = {
      groups = [ cfg.group ];
      allowRunAsUsers = [ cfg.user ];
    };

    nix-bitcoin.secrets = {
      lnd-wallet-password.user = cfg.user;
      lnd-key.user = cfg.user;
      lnd-cert.user = cfg.user;
      lnd-cert.permissions = "444"; # world readable
    };
    # Advantages of manually pre-generating certs:
    # - Reduces dynamic state
    # - Enables deployment of a mesh of server plus client nodes with predefined certs
    nix-bitcoin.generateSecretsCmds.lnd = ''
      makePasswordSecret lnd-wallet-password
      makeCert lnd '${nbLib.mkCertExtraAltNames cfg.certificate}'
    '';
  };
}
