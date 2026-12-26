{ config, lib, pkgs, utils, ... }:

with lib;
let
  options.services.barkd = {
    enable = mkEnableOption ''
      barkd, the REST daemon of Bark, a wallet for the Ark protocol built by Second.
      Ark lets users hold and send bitcoin off-chain in cooperation with an
      Ark server, while keeping the ability to exit on-chain unilaterally
    '';
    package = mkOption {
      type = types.package;
      default = nbPkgs.bark-wallet;
      defaultText = "config.nix-bitcoin.pkgs.bark-wallet";
      description = "The package providing the `bark` and `barkd` binaries.";
    };
    network = mkOption {
      type = types.enum [ "mainnet" "signet" "mutinynet" "regtest" ];
      default = "signet";
      description = ''
        The Bitcoin network of the wallet.

        `mutinynet` requires {option}`chainSource` `esplora`, because
        {option}`services.bitcoind` doesn't support it.
      '';
    };
    arkServer = mkOption {
      type = types.nullOr types.str;
      default = if cfg.network == "signet" then "https://ark.signet.2nd.dev" else null;
      defaultText = ''if network == "signet" then "https://ark.signet.2nd.dev" else null'';
      description = ''
        URL of the Ark server.
        Required for all networks except `signet`, where Second's public
        signet Ark server is used by default.
      '';
    };
    chainSource = mkOption {
      type = types.enum [ "esplora" "bitcoind" ];
      default = "esplora";
      description = ''
        Where barkd gets blockchain data from.

        - `esplora`: An Esplora HTTP API, set via {option}`esploraUrl`.
          The wallet asks this server about each of its addresses, so the
          server can link them to each other. Use `bitcoind` on mainnet.
        - `bitcoind`: The local {option}`services.bitcoind` instance, via a
          dedicated `barkd` RPC user, on mainnet, signet or regtest. This enables
          `txindex` in bitcoind, which Bark requires, and requires {option}`network`
          to match the bitcoind network.
          Bark never sends bitcoind RPC through a proxy, so with
          {option}`tor.proxy` only the Ark server and Esplora connections use Tor.
      '';
    };
    esploraUrl = mkOption {
      type = types.nullOr types.str;
      default = {
        mainnet = "https://mempool.second.tech/api";
        signet = "https://esplora.signet.2nd.dev";
        mutinynet = "https://mutinynet.com/api";
        regtest = null;
      }.${cfg.network};
      defaultText = "A public Esplora instance for the network (none for regtest)";
      description = "URL of the Esplora HTTP API. Only used when {option}`chainSource` is `esplora`.";
    };
    address = mkOption {
      type = nbLib.types.ipAddress;
      default = "127.0.0.1";
      description = "Address to listen for REST API connections.";
    };
    port = mkOption {
      type = nbLib.types.nonZeroPort;
      # barkd's own default (3000) is the default port of RTL
      default = 3030;
      description = "Port to listen for REST API connections.";
    };
    dataDir = mkOption {
      type = types.path;
      # A path literal in a string would copy the wallet into the Nix store
      apply = toString;
      default = "/var/lib/barkd";
      description = ''
        The data directory for barkd.
        It holds the wallet mnemonic (file `mnemonic`), the wallet database and
        the REST API auth token (file `auth_token`).
      '';
    };
    createWallet = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Create a new wallet with a fresh mnemonic when barkd starts and no wallet exists.
        This requires the Ark server and the chain source to be reachable.

        Disable this to restore a wallet from an existing mnemonic.
        See the Bark page of the bitcoinix documentation (docs/service/barkd.md).
      '';
    };
    extraConfig = mkOption {
      type = types.lines;
      default = "";
      example = ''
        vtxo_refresh_expiry_threshold = 288
      '';
      description = ''
        Extra lines appended to the Bark configuration file ({file}`config.toml`).
        Values must be valid TOML, e.g. strings quoted and escaped.

        See the `Config` struct in
        https://gitlab.com/ark-bitcoin/bark/-/blob/master/bark/src/config.rs
        for all available options.
      '';
    };
    extraArgs = mkOption {
      type = types.separatedString " ";
      default = "";
      description = "Extra command line arguments passed to barkd.";
    };
    user = mkOption {
      type = types.str;
      default = "barkd";
      description = "The user as which to run barkd.";
    };
    group = mkOption {
      type = types.str;
      default = cfg.user;
      defaultText = "config.services.barkd.user";
      description = "The group as which to run barkd.";
    };
    fingerprintTool = mkOption {
      internal = true;
      readOnly = true;
      description = ''
        Prints the fingerprint that Bark stores with a wallet created from the
        mnemonic on stdin: of the key at m/350' (`BARK_PURPOSE_INDEX` in
        bark/src/lib.rs), derived from the BIP39 seed without a passphrase.
        The backup checks with it that a mnemonic belongs to a database.
      '';
      default = pkgs.writers.writePython3 "barkd-fingerprint" {
        libraries = [ pkgs.python3Packages.bip32 ];
      } ''
        import hashlib
        import sys
        import unicodedata

        from bip32 import BIP32

        words = " ".join(unicodedata.normalize("NFKD", sys.stdin.read()).split())
        seed = hashlib.pbkdf2_hmac("sha512", words.encode(), b"mnemonic", 2048)
        pubkey = BIP32.from_seed(seed).get_pubkey_from_path("m/350h")
        key_id = hashlib.new("ripemd160", hashlib.sha256(pubkey).digest())
        print(key_id.hexdigest()[:8])
      '';
    };
    cli = mkOption {
      readOnly = true;
      default = pkgs.writers.writeBashBin "barkd-cli" ''
        # Usage: barkd-cli <API path> [curl args...]
        # Example: barkd-cli wallet/balance
        # Switch user because Bark makes the data dir accessible by its owner only.
        set -euo pipefail
        if [[ $# -lt 1 ]]; then
          echo "Usage: barkd-cli <API path below /api/v1/> [curl args...]" >&2
          exit 1
        fi
        path=$1
        shift
        ${optionalString (!config.nix-bitcoin.netns-isolation.enable) ''
          # While barkd is down, another local user can listen on its port.
          # So send the token only if barkd's user owns all listeners on it.
          # `ss -e` shows the uid of each socket's owner, except for root.
          uid=$(${pkgs.coreutils}/bin/id -u ${escapeShellArg cfg.user})
          owned=0
          other=0
          while read -r listener; do
            if [[ " $listener " == *" uid:$uid "* ]]; then
              owned=1
            else
              other=1
            fi
          done < <(${pkgs.iproute2}/bin/ss -Htlne "sport = :${toString cfg.port}")
          if [[ $owned == 0 || $other == 1 ]]; then
            echo "Not sending the auth token: barkd isn't running, or another user listens on port ${toString cfg.port}." >&2
            exit 1
          fi
        ''}
        exec ${runAsUser} ${cfg.user} ${pkgs.bash}/bin/bash -c '
          set -euo pipefail
          token_file=$1
          path=$2
          shift 2
          # Pass the token via a file descriptor because argv is
          # world-readable through /proc/<pid>/cmdline
          exec ${pkgs.curl}/bin/curl -sS --fail-with-body \
            -H @<(printf "Authorization: Bearer %s\n" "$(cat -- "$token_file")") \
            "http://${nbLib.addressWithPort cfg.address cfg.port}/api/v1/$path" "$@"
        ' barkd-cli ${escapeShellArg "${cfg.dataDir}/auth_token"} "$path" "$@"
      '';
      defaultText = "(See source)";
      description = "Binary to call the barkd REST API as the barkd user.";
    };
    inherit (nbLib) tor;
  };

  cfg = config.services.barkd;
  nbLib = config.nix-bitcoin.lib;
  nbPkgs = config.nix-bitcoin.pkgs;
  secretsDir = config.nix-bitcoin.secretsDir;
  runAsUser = config.nix-bitcoin.runAsUserCmd;
  bitcoind = config.services.bitcoind;

  useBitcoind = cfg.chainSource == "bitcoind";
  # Wallet creation dirs inside the data dir. ./backups.nix leaves out `wallet-create.*`.
  stagingDir = "wallet-create.tmp";
  stagedDir = "wallet-create.done";
  torProxy = "socks5h://${config.nix-bitcoin.torClientAddressWithPort}";
  torSocksUnits = optionals cfg.tor.proxy config.nix-bitcoin.torSocksUnits;

  # A JSON string is a valid TOML basic string
  tomlString = builtins.toJSON;
  configFile = pkgs.writeText "barkd-config.toml" ''
    server_address = ${tomlString cfg.arkServer}
    ${optionalString (!useBitcoind) ''
      esplora_address = ${tomlString cfg.esploraUrl}
    ''}
    ${optionalString useBitcoind ''
      bitcoind_address = ${tomlString "http://${nbLib.addressWithPort bitcoind.rpc.address bitcoind.rpc.port}"}
      bitcoind_user = ${tomlString bitcoind.rpc.users.barkd.name}
    ''}
    ${optionalString cfg.tor.proxy ''
      socks5_proxy = ${tomlString torProxy}
    ''}
    ${cfg.extraConfig}
  '';
  # The data dir without empty and `.` parts
  dataDirParts = filter (part: part != "" && part != ".") (splitString "/" cfg.dataDir);
  normalDataDir = "/" + concatStringsSep "/" dataDirParts;
  # Directories that other users and services need to reach
  sharedDirs = [
    "/" "/boot" "/dev" "/etc" "/home" "/media" "/mnt" "/nix" "/nix/store" "/nix/var" "/opt"
    "/proc" "/root" "/run" "/srv" "/sys" "/tmp" "/usr" "/var" "/var/cache" "/var/db"
    "/var/empty" "/var/lib" "/var/lib/private" "/var/log" "/var/spool" "/var/tmp"
  ];
in {
  inherit options;

  config = mkIf cfg.enable (mkMerge [
  {
    assertions = [
      { assertion = cfg.arkServer != null;
        message = "services.barkd.arkServer must be set for network `${cfg.network}`.";
      }
      { assertion = useBitcoind || cfg.esploraUrl != null;
        message = "services.barkd.esploraUrl must be set when chainSource is `esplora`.";
      }
      { assertion = !useBitcoind || cfg.network == bitcoind.network;
        message = ''
          services.barkd.network (`${cfg.network}`) must match services.bitcoind.network
          (`${bitcoind.network}`) when services.barkd.chainSource is `bitcoind`.
        '';
      }
      { assertion = !useBitcoind || bitcoind.prune == 0;
        message = "barkd requires bitcoind `txindex`, which does not support pruning.";
      }
      { assertion = !(elem ".." dataDirParts) && !(elem normalDataDir sharedDirs);
        message = ''
          services.barkd.dataDir (`${cfg.dataDir}`) must be a directory of barkd's own,
          without `..`. barkd's tmpfiles rule makes it owned by barkd with mode 0700,
          also if it exists, so it must not be a shared system directory like /var/lib.
        '';
      }
    ];

    environment.systemPackages = [ cfg.package (hiPrio cfg.cli) ];

    systemd.tmpfiles.rules = [
      # Bark requires the data dir to be accessible by its owner only
      "d ${nbLib.unitPath cfg.dataDir} 0700 ${cfg.user} ${cfg.group} - -"
    ];

    systemd.services.barkd = {
      wantedBy = [ "multi-user.target" ];
      unitConfig.RequiresMountsFor = [ (nbLib.unitPath cfg.dataDir) ];
      wants = [ "network-online.target" ];
      # Also the Tor SOCKS socket, so this connects to its port only while
      # systemd holds it
      bindsTo = torSocksUnits;
      after = [ "network-online.target" ] ++ torSocksUnits;
      preStart = ''
        dataDir=${escapeShellArg cfg.dataDir}
        # Build the whole config first, then replace the file in one step.
        # The data dir is writable by the service user, so a redirect into
        # `config.toml` could follow a symlink.
        # Read each file in a substitution of its own: `set -e` doesn't stop
        # at a failed command inside a larger `$(...)`.
        conf=$(cat '${configFile}')
        ${optionalString useBitcoind ''
          if ! pass=$(cat '${secretsDir}/bitcoin-rpcpassword-barkd') || [[ ! $pass ]]; then
            echo "Can't read the bitcoind RPC password." >&2
            exit 1
          fi
          # Escape the password for a TOML basic string
          pass=''${pass//\\/\\\\}
          pass=''${pass//\"/\\\"}
          conf+=$'\n'"bitcoind_pass = \"$pass\""
        ''}
        install -T -m 600 <(echo "$conf") "$dataDir/config.toml"

        # `bark create` writes the mnemonic before it contacts the Ark server,
        # so an interrupted creation would leave a wallet that barkd can't open.
        # The wallet is therefore created in `staging` and, once complete, renamed
        # to `staged` and moved into the data dir, the mnemonic last. A mnemonic
        # in the data dir thus always belongs to a complete wallet.
        staging=$dataDir/${stagingDir}
        staged=$dataDir/${stagedDir}
        moveStagedWallet() {
          for file in db.sqlite mnemonic; do
            if [[ -e $staged/$file ]]; then
              if [[ -e $dataDir/$file ]]; then
                echo "Not moving the new Bark wallet into place: $dataDir/$file exists." >&2
                exit 1
              fi
              # Bark doesn't sync the mnemonic. Persist the file before its new name.
              sync -- "$staged/$file"
              mv -T -- "$staged/$file" "$dataDir/$file"
            fi
          done
          sync -- "$dataDir"
          rm -rf -- "$staged"
        }
        if [[ -e $staged ]]; then
          if [[ -e $dataDir/mnemonic ]]; then
            # The move finished, or a wallet was restored since.
            # barkd never used the staged wallet.
            rm -rf -- "$staged"
          else
            echo "Finish moving the created Bark wallet into place"
            moveStagedWallet
          fi
        fi
        # Left by an interrupted creation. Bark rejects unexpected contents in
        # the data dir, also when creating a wallet via the REST API.
        rm -rf -- "$staging"

        # Bark would create an empty database for the mnemonic, then fail to
        # open the wallet. A backup would take that database for the wallet's.
        if [[ -e $dataDir/mnemonic && ! -e $dataDir/db.sqlite ]]; then
          echo "Not starting barkd: the Bark wallet has a mnemonic, but no database $dataDir/db.sqlite." >&2
          echo "Restore the database, or restore the wallet from the mnemonic, see docs/service/barkd.md." >&2
          exit 1
        fi

        ${optionalString cfg.createWallet ''
          if [[ ! -e $dataDir/mnemonic ]]; then
            # A database or a journal of one. SQLite would roll a leftover
            # journal back into the new database and corrupt it.
            for file in "$dataDir"/db.sqlite "$dataDir"/db.sqlite-*; do
              if [[ -e $file ]]; then
                echo "Not creating a Bark wallet: $file exists without a mnemonic." >&2
                exit 1
              fi
            done
            echo "Create Bark wallet"
            mkdir -- "$staging"
            # Without config flags, `bark create` uses the existing config.toml
            install -T -m 600 <(echo "$conf") "$staging/config.toml"
            ${cfg.package}/bin/bark --datadir "$staging" --no-logfile \
              create --${cfg.network}
            mv -T -- "$staging" "$staged"
            moveStagedWallet
          fi
        ''}
      '';
      serviceConfig = nbLib.defaultHardening // {
        # Without `--no-logfile`, barkd also appends its log to `debug.log` in
        # the data dir, which is never rotated. The journal has the same log.
        ExecStart = ''
          ${cfg.package}/bin/barkd \
          --datadir ${utils.escapeSystemdExecArg cfg.dataDir} \
          --no-logfile \
          --host ${cfg.address} \
          --port ${toString cfg.port} \
          ${cfg.extraArgs}
        '';
        User = cfg.user;
        Group = cfg.group;
        # Bark creates its database with the default umask and warns about it
        UMask = "0077";
        Restart = "on-failure";
        RestartSec = "10s";
        # Wallet creation and the initial sync need network round trips
        TimeoutStartSec = "5min";
        ReadWritePaths = [ (nbLib.unitPath cfg.dataDir) ];
      } // nbLib.allowedIPAddresses cfg.tor.enforce;
      # TODO-EXTERNAL:
      # `socks5_proxy` in config.toml doesn't cover the chain source client that
      # wallet creation uses (`bark create` and the REST `wallet/create`), so
      # creation would contact Esplora directly. That client honours the standard
      # proxy variables, so set them until Bark passes `socks5_proxy` there:
      # https://gitlab.com/ark-bitcoin/bark/-/merge_requests/2674
      # The bitcoind RPC client never uses a proxy (bark/src/chain.rs), so the
      # local bitcoind stays reachable with netns-isolation. `NO_PROXY` keeps the
      # local and netns addresses direct in any case.
      environment = mkIf cfg.tor.proxy {
        ALL_PROXY = torProxy;
        NO_PROXY = "localhost,127.0.0.1,::1,169.254.0.0/16";
      };
    };

    users.users.${cfg.user} = {
      isSystemUser = true;
      inherit (cfg) group;
    };
    users.groups.${cfg.group} = {};
    # Used by `barkd-cli`
    nix-bitcoin.operator.allowRunAsUsers = [ cfg.user ];
  }

  (mkIf useBitcoind {
    services.bitcoind = {
      enable = true;
      txindex = true;
      # Its own user, see ./bitcoind-rpc-public-whitelist.nix
      rpc.users.barkd = {
        passwordHMACFromFile = true;
        # Bark submits exit and CPFP transactions as packages.
        # An empty public whitelist disables whitelisting, so it stays empty here too.
        rpcwhitelist = let public = bitcoind.rpc.users.public.rpcwhitelist; in
          optionals (public != []) (public ++ [ "submitpackage" ]);
      };
    };

    nix-bitcoin.secrets = {
      bitcoin-rpcpassword-barkd = {
        inherit (bitcoind) user;
        inherit (cfg) group;
      };
      bitcoin-HMAC-barkd.user = bitcoind.user;
    };
    nix-bitcoin.generateSecretsCmds.barkd = ''
      makeBitcoinRPCPassword barkd
    '';

    systemd.services.barkd = {
      # See ./electrs.nix for why barkd is wanted by bitcoind
      wantedBy = [ "bitcoind.service" ];
      requires = [ "bitcoind.service" ];
      # preStart reads the RPC password. So that a switch runs setup-secrets
      # first (not `requires`, see ./bitcoind.nix)
      wants = [ "nix-bitcoin-secrets.target" ];
      after = [ "bitcoind.service" "nix-bitcoin-secrets.target" ];
    };
  })
  ]);
}
