{ config, lib, pkgs, ... }:

with lib;
let
  options.services.backups = {
    enable = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Enable backups of node data.
        This uses the NixOS duplicity service.
        To further configure the backup, you can set NixOS options `services.duplicity.*`.
        The `services.duplicity.cleanup.*` options are particularly useful.

        If a database dump or a wallet/mint snapshot fails, the `duplicity` unit
        still backs up all other files and then fails.

        When cdk-mintd is enabled, briefly stop it to snapshot its complete data
        directory and signing secrets, then restart it if it was running. Only
        the staged copy is archived, never the live mint databases.

        When barkd is enabled, copy its wallet database consistently, without
        stopping barkd, together with the mnemonic that belongs to it. Only the
        copies are archived, never the live database or mnemonic.

        When Orchard is enabled, stage its database and settings key together
        without stopping Orchard. Archive only the staged copies, not its data directory.

        The backup leaves out the Lightning channel databases, because restoring a
        copy of them can lose all funds in their channels. See
        docs/service/backups.md.

        With {option}`nix-bitcoin.generateSecrets`, the backups are encrypted with
        the generated password `backup-encryption-password` in
        {option}`nix-bitcoin.secretsDir`. The backups include it, but you need it
        to decrypt them. Keep a copy off the node.
      '';
    };
    with-bulk-data = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Whether to also backup Bitcoin blockchain and other bulk data.
      '';
    };
    destination = mkOption {
      type = types.str;
      default = "file:///var/lib/localBackups";
      description = ''
        Where to back up to.
      '';
    };
    frequency = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = ''
        Run backup with the given frequency. If null, do not run automatically.
      '';
    };
    postgresqlDatabases = mkOption {
      type = types.listOf types.str;
      default = [];
      description = ''
        List of database names to backup.
        Don't list the database of Core Lightning when it uses PostgreSQL. A dump is an
        outdated copy of its channel state, and restoring it can lose all funds in its
        channels.
        The same applies to lnd with `db.backend=postgres` in
        {option}`services.lnd.extraConfig`.
      '';
    };
    extraFiles = mkOption {
      type = types.listOf types.str;
      default = [];
      example = [ "/var/lib/nginx" ];
      description = "Additional files to be appended to filelist.";
    };
  };

  cfg = config.services.backups;
  nbLib = config.nix-bitcoin.lib;

  # duplicity matches paths as strings, so resolve `.` and `..`
  normalisePath = path: "/" + concatStringsSep "/" (foldl' (parts: part:
    if part == "" || part == "." then parts
    else if part == ".." then (if parts == [] then [] else init parts)
    else parts ++ [ part ]
  ) [] (splitString "/" (toString path)));

  # duplicity reads each line as a glob. A one-char class matches the char itself.
  escapeGlob = replaceStrings [ "[" "*" "?" ] [ "[[]" "[*]" "[?]" ];

  # Never back up the Lightning channel databases. The daemons write them while the
  # backup runs, and a node that runs from an outdated copy can broadcast a revoked
  # channel state. The peer can then take all funds in that channel.
  # lnd's `graph` dir holds `channel.db` and its other channel state databases.
  channelDatabases = let
    inherit (config.services) clightning;
    inherit (clightning) replication;
    # Core Lightning's `wallet` can set its own SQLite files, a main database and a
    # replica. Like Core Lightning, split at the first `:` only.
    walletPaths = let
      parts = splitString ":" (removePrefix "sqlite3://" clightning.wallet);
    in filter (path: path != "") (optionals (clightning.wallet != null && hasPrefix "sqlite3://" clightning.wallet)
      ([ (head parts) ] ++ optional (length parts > 1) (concatStringsSep ":" (tail parts))));
    # Relative wallet paths start in the network dir. Match every network so a
    # switch cannot put a previous network's database back in the archive.
    walletGlob = path: normalisePath (
      if hasPrefix "/" path then escapeGlob path else "${escapeGlob clightning.dataDir}/*/${escapeGlob path}"
    );
    localDir = replication.local.directory;
    localReplicas = optionals (localDir != null) (map (name: "${localDir}/${name}")
      (attrValues (import ./clightning-replica-files.nix)));
    dbGlobs = unique (map walletGlob ([ "lightningd.sqlite3" ] ++ walletPaths ++ localReplicas));
  in concatMap (db: [ db "${db}-*" ]) dbGlobs
    # gocryptfs keeps the encrypted replica in this dir, see ./clightning-replication.nix
    ++ optional (localDir != null) (escapeGlob (normalisePath "${toString localDir}/lightningd-db"))
    # The SSHFS and gocryptfs mounts, `mountsDir` in ./clightning-replication.nix
    ++ optional (replication.enable && (replication.sshfs.destination != null || replication.encrypt))
      (escapeGlob "/var/cache/clightning-replication")
    ++ [ (escapeGlob (normalisePath "${toString config.services.lnd.dataDir}/graph")) ];

  backupRoot = normalisePath config.services.duplicity.root;
  inBackupRoot = path: hasPrefix "${removeSuffix "/" backupRoot}/" "${removeSuffix "/" path}/";

  # duplicity's `glob_to_regex` for the lines checked here. They use only `*` and
  # the one-char classes of `escapeGlob`, because all paths in them are escaped.
  globRegex = glob: concatMapStrings (part:
    if isString part then escapeRegex part
    else if head part == "*" then "[^/]*"
    else escapeRegex (substring 1 1 (head part))
  ) (builtins.split "(\\*|\\[.])" glob);

  # duplicity fails on a line that can't match its root, a parent of it or a path in it.
  # Like duplicity's `select_fn_from_glob`, accept a line when the root is in a match of
  # its glob or matches the glob's leading components.
  matchesBackupRoot = line: let
    glob = removeSuffix "/" (removePrefix "- " line);
    components = splitString "/" glob;
    leading = genList (n: concatStringsSep "/" (take (n + 1) components)) (length components);
    matchesRoot = regex: builtins.match regex backupRoot != null;
  in matchesRoot "${globRegex glob}(/.*)?"
    || any (prefix: matchesRoot (globRegex (if prefix == "" then "/" else prefix))) leading;

  # Before extraFiles: never include live mint data or partial snapshots.
  mintLines = optionals mint.enable [
    "- ${escapeGlob (normalisePath mint.dataDir)}"
    "${mintBackupDir}/current"
    "- ${mintBackupDir}"
  ];

  # Before extraFiles: never include the live Bark wallet database, which barkd
  # writes while the backup runs, or the live mnemonic, which could belong to
  # another wallet than the database copy by the time duplicity reads it. The
  # backup has the pair that `barkd-backup` staged instead. The NWC connections
  # could belong to another wallet as well, and a restored wallet gets new ones,
  # see docs/service/barkd.md. The rest of the data dir is part of `nodeDataPaths`.
  barkdLines = let
    dir = escapeGlob (dataPath barkd.dataDir);
    db = "${dir}/db.sqlite";
  in optionals barkd.enable [
    "- ${db}"
    # Its rollback journal
    "- ${db}-*"
    "- ${dir}/mnemonic"
    "- ${dir}/nwc.json"
    # Bark's temp files of atomic writes, e.g. of `nwc.json`
    "- ${dir}/.*.tmp"
    # A new wallet before barkd moves it into place, see ./barkd.nix
    "- ${dir}/wallet-create.*"
    "${barkdBackupDir}/current"
    "- ${barkdBackupDir}"
  ];

  # Before extraFiles: never include Orchard's live data. Orchard can write its data dir,
  # so root must not read it. Besides the staged files, it holds only the generated
  # `config.json`, and `tmp` with copies of the mint's database.
  orchardLines = optionals orchard.enable [
    "- ${escapeGlob (dataPath orchard.dataDir)}"
    "${orchardBackupDir}/current"
    "- ${orchardBackupDir}"
  ];

  # duplicity reads each line as a glob and rejects `//`, so normalise the paths and
  # escape their glob chars. `toString` keeps a path literal out of the store.
  dataPath = path: normalisePath (toString path);
  bulkDataExclusions = map (path: "- ${escapeGlob (dataPath path)}") (optionals (!cfg.with-bulk-data)
    (concatMap (dir: map (subdir: "${toString dir}/${subdir}") [ "blocks" "chainstate" "indexes" ]) bulkDataDirs));
  nodeDataPaths = map dataPath ([ bitcoind.dataDir config.services.clightning.dataDir config.services.lnd.dataDir ]
    ++ optional config.services.unbeholden-lnurl.enable config.services.unbeholden-lnurl.dataDir
    ++ optional cfg.with-bulk-data config.services.electrs.dataDir
    ++ [ config.services.nbxplorer.dataDir config.services.btcpayserver.dataDir ]
    # Holds RTL's 2FA secret in `RTL-Config.json`
    ++ optional config.services.rtl.enable config.services.rtl.dataDir
    # `barkdLines` handle the Bark wallet's mnemonic and database
    ++ optional barkd.enable barkd.dataDir
    ++ optional config.nix-bitcoin.generateSecrets config.nix-bitcoin.secretsDir
    ++ [ "/var/lib/tor" "/var/lib/nixos" ]
    ++ postgresqlBackupPaths);
  nodeDataLines = bulkDataExclusions ++ map escapeGlob nodeDataPaths;

  # Data that a narrower `services.duplicity.root` leaves out of the backup, in full or in part
  outsideBackupRoot = filter (path: !inBackupRoot path)
    (unique (filter (line: !hasPrefix "- " line) (mintLines ++ barkdLines ++ orchardLines) ++ nodeDataPaths));

  # Potential backup file paths are matched against filelist
  # entries from top to bottom.
  # The first match determines inclusion or exclusion.
  # The channel databases come first, so that `extraFiles` can't include them.
  includeFileList = builtins.toFile "filelist.txt" ''
    ${concatStringsSep "\n" (filter matchesBackupRoot (map (path: "- ${path}") channelDatabases))}

    ${concatStringsSep "\n" (filter matchesBackupRoot mintLines)}

    ${concatStringsSep "\n" (filter matchesBackupRoot (barkdLines ++ orchardLines))}

    ${builtins.concatStringsSep "\n" cfg.extraFiles}

    ${concatStringsSep "\n" (filter matchesBackupRoot nodeDataLines)}

    # Exclude all unspecified files and directories
    - /
  '';

  # duplicity stores a symlink as a link and does not enter a symlink in the
  # path, so a backup of such a path reports success without the files.
  # Check the paths this module adds. `extraFiles` can name a link on purpose.
  # A link inside a data dir, such as blocks on another disk, stays allowed.
  # Only paths the root includes. A narrower root leaves the others out, and a
  # linked directory outside the root must not fail that partial backup.
  # The wallet copies are a staged directory of their own, inside the data dir.
  checkedBackupPaths = unique (
    [ backupRoot ] ++ filter (path: inBackupRoot (normalisePath path)) (
      nodeDataPaths
      ++ optional (backupWallets && localBitcoind) (normalisePath walletBackupDir)
      ++ optional mint.enable "${mintBackupDir}/current"
      ++ optional barkd.enable "${barkdBackupDir}/current"
      ++ optional orchard.enable "${orchardBackupDir}/current"
    )
  );
  checkBackupPaths = ''
    check_backup_path() {
      local path=$1 rest prefix=""
      # A missing path is left out, as before. A dangling symlink is not missing.
      if [[ ! -e "$path" && ! -L "$path" ]]; then
        return 0
      fi
      rest=''${path#/}
      while [[ -n $rest ]]; do
        if [[ $rest == */* ]]; then
          prefix="$prefix/''${rest%%/*}"
          rest=''${rest#*/}
        else
          prefix="$prefix/$rest"
          rest=
        fi
        if [[ -L "$prefix" ]]; then
          echo "The backup path $path is a symlink or has a symlink in its path: $prefix." >&2
          echo "Set the matching option to the real path, or replace the symlink with that path." >&2
          exit 1
        fi
      done
    }
  '' + concatMapStrings (path: "check_backup_path ${escapeShellArg path}\n") checkedBackupPaths;

  postgresqlBackupDir = config.services.postgresqlBackup.location;
  # File name suffixes used by the NixOS postgresqlBackup module
  postgresqlBackupSuffix = {
    none = "";
    gzip = ".gz";
    zstd = ".zstd";
  }.${config.services.postgresqlBackup.compression};
  postgresqlBackupPaths = map (db: "${postgresqlBackupDir}/${db}.sql${postgresqlBackupSuffix}") cfg.postgresqlDatabases;
  postgresqlBackupServices = map (db: "postgresqlBackup-${db}.service") cfg.postgresqlDatabases;

  # bitcoind writes the files of loaded wallets while the backup runs, and a copy
  # made during a write is torn. Before each backup, bitcoind writes a consistent
  # copy of each loaded wallet to this dir, which the backup includes with the data dir.
  bitcoind = config.services.bitcoind;
  # Inactive public chains can still occupy the data directory after a switch.
  # Regtest blocks remain part of the backup.
  bulkDataDirs = [ bitcoind.dataDir "${bitcoind.dataDir}/signet" "${bitcoind.dataDir}/testnet4" ];
  walletBackupDir = "${bitcoind.dataDir}/wallet-backups";
  backupWallets = bitcoind.enable && bitcoind.disablewallet != true;
  # The bitcoind-remote preset replaces the daemon with a oneshot unit, and the
  # wallets live on the remote node. Don't use this to decide whether a
  # `systemd.services` attribute exists, which would recurse.
  localBitcoind = config.systemd.services.bitcoind.serviceConfig.Type == "notify";
  backupWalletsScript = let
    # Skip `bitcoin.conf`. Older versions let the operator replace that file in the
    # data dir.
    # bitcoind writes its cookie to /run/bitcoind, see ./bitcoind.nix.
    cli = concatStringsSep " " [
      "${config.nix-bitcoin.pkgs.bitcoind}/bin/bitcoin-cli -noconf"
      "-rpcconnect=${nbLib.address bitcoind.rpc.address} -rpcport=${toString bitcoind.rpc.port}"
      "-rpccookiefile=/run/bitcoind/.cookie"
    ];
    jq = "${pkgs.jq}/bin/jq";
  in ''
    dir='${walletBackupDir}'
    # Only keep files made for this backup. Delete only the files this script writes.
    # The dir can also hold other files, like a wallet of the same name.
    find "$dir" -mindepth 1 -maxdepth 1 -regextype posix-extended -type f \
      -regex '.*/wallet-([0-9a-f]{64}\.dat|names\.json)(\.tmp)?' -delete

    state=$(systemctl is-active bitcoind.service) || true
    case $state in
      active) ;;
      # A stopped bitcoind writes no wallet, so its wallet files are consistent
      inactive|failed) exit 0 ;;
      *) echo "Error: bitcoind is $state" >&2; exit 1 ;;
    esac

    wallets=$(${cli} listwallets)
    mapfile -d "" names < <(${jq} --raw-output0 '.[]' <<< "$wallets")
    status=0
    index='{}'
    for name in "''${names[@]}"; do
      # The hash keeps the file name short for any wallet name
      file=wallet-$(printf '%s' "$name" | sha256sum | cut -d ' ' -f 1).dat
      # A failed copy leaves no file
      if ${cli} -rpcwallet="$name" backupwallet "$dir/$file.tmp"; then
        mv -T "$dir/$file.tmp" "$dir/$file"
        index=$(${jq} --arg file "$file" --arg name "$name" '.[$file] = $name' <<< "$index")
      else
        echo "Error: Can't copy bitcoind wallet '$name'" >&2
        rm -f "$dir/$file.tmp"
        status=1
      fi
    done
    # Lets a restore find the copy of each wallet
    printf '%s\n' "$index" > "$dir/wallet-names.json.tmp"
    mv -T "$dir/wallet-names.json.tmp" "$dir/wallet-names.json"
    exit $status
  '';

  mint = config.services.cdk-mintd;
  mintBackupDir = "/var/lib/cdk-mintd-backup";
  # A switch restarts a changed setup-secrets after its daemon-reload (up to 3 min), the
  # user units and the reloads, but before slow units finish starting. 300 s leaves
  # margin for that and the activation, and the snapshot keeps most of its start timeout.
  setupSecretsWaitSec = 300;
  asMint = "setpriv --reuid=${escapeShellArg mint.user} --regid=${escapeShellArg mint.group} --init-groups --";
  mintBackupManifest = pkgs.writeText "cdk-mintd-backup-manifest.json" (builtins.toJSON {
    format = 1;
    inherit (mint) dataDir seedFile;
    mnemonicFile = if mint.onchain.enable then mint.onchain.mnemonicFile else null;
  });
  # Data and staging directories must not overlap: staging removes old snapshots.
  overlapsStaging = stagingDir: path: let
    p = normalisePath path;
  in p == "/" || p == stagingDir || hasPrefix "${stagingDir}/" p || hasPrefix "${p}/" stagingDir;
  overlapsMintStaging = overlapsStaging mintBackupDir;

  # barkd writes its SQLite database while the backup runs, so a copy of the file
  # can be torn. Before each backup, the `barkd-backup` unit writes a consistent
  # copy to this dir.
  barkd = config.services.barkd;
  barkdBackupDir = "/var/lib/barkd-backup";

  orchard = config.services.orchard;
  orchardBackupDir = "/var/lib/orchard-backup";

  dumpServices = postgresqlBackupServices
    ++ optional (backupWallets && localBitcoind) "bitcoind-wallet-backup.service"
    # Before the mint's backup, which restarts Orchard. The copy blocks Orchard's
    # writes, and a blocked database migration could fail its start.
    ++ optional orchard.enable "orchard-backup.service"
    ++ optional mint.enable "cdk-mintd-backup.service"
    ++ optional barkd.enable "barkd-backup.service";
in {
  inherit options;

  config = mkIf cfg.enable {
      assertions = [{
        # `toString` keeps a path literal out of the store
        assertion = !elem ".." (splitString "/" (toString config.services.duplicity.root));
        message = ''
          `services.duplicity.root` must not contain `..`. duplicity matches its file list
          against the root as written, so the exclusions of the channel databases
          wouldn't match below such a root.
        '';
      }] ++ optional mint.enable {
        assertion = !any overlapsMintStaging ([ mint.dataDir mint.seedFile ]
          ++ optional mint.onchain.enable mint.onchain.mnemonicFile);
        message = "cdk-mintd data and secrets must not overlap ${mintBackupDir}, which is reserved for backup staging.";
      } ++ optional barkd.enable {
        assertion = !overlapsStaging barkdBackupDir barkd.dataDir;
        message = "services.barkd.dataDir must not overlap ${barkdBackupDir}, which is reserved for backup staging.";
      } ++ optionals orchard.enable (map (dir: {
        assertion = !any (overlapsStaging dir) [ orchard.dataDir orchard.setupKeyFile ];
        message = "Orchard data and setup key must not overlap ${dir}, which is reserved for backup staging.";
      }) [ mintBackupDir barkdBackupDir orchardBackupDir ] ++ [{
        assertion = !any (overlapsStaging orchardBackupDir) (
          optionals mint.enable ([ mint.dataDir mint.seedFile ] ++ optional mint.onchain.enable mint.onchain.mnemonicFile)
          ++ optional barkd.enable barkd.dataDir);
        message = "Mint data, mint secrets and Bark data must not overlap ${orchardBackupDir}, which is reserved for backup staging.";
      }]);

      warnings = optional (outsideBackupRoot != [])
        "services.backups: `services.duplicity.root` leaves these paths out of the backup, in full or in part: ${concatStringsSep ", " outsideBackupRoot}";

      environment.systemPackages = [ pkgs.duplicity ];

      services.duplicity = {
        enable = true;
        inherit includeFileList;
        fullIfOlderThan = mkDefault "1M";
        targetUrl = cfg.destination;
        inherit (cfg) frequency;
        secretFile = "${config.nix-bitcoin.secretsDir}/backup-encryption-env";
      };

      systemd.services.duplicity = {
        after = [ "nix-bitcoin-secrets.target" ];
        # Dump the databases and copy the bitcoind wallets before each backup.
        # A failed dump fails the unit, but only after all other files have been
        # backed up, so that a database problem doesn't block e.g. channel backups.
        preStart = ''
          ${checkBackupPaths}
          ${optionalString mint.enable ''
            # Also invalidate the previous snapshot if the dump unit cannot
            # start at all (masked, start-limited or failing unit setup).
            rm -rf -- ${mintBackupDir}/current
          ''}
          ${optionalString barkd.enable ''
            # Like the mint snapshot, a backup must not take an old copy for current
            rm -rf -- ${barkdBackupDir}/current
          ''}
          ${optionalString orchard.enable ''
            rm -rf -- ${orchardBackupDir}/current
          ''}
          for unit in ${toString dumpServices}; do
            if ! ${config.systemd.package}/bin/systemctl start "$unit"; then
              echo "$unit" >> "$RUNTIME_DIRECTORY/failed-dumps"
            fi
          done
          # A dump or snapshot can create a path that was missing above. Check
          # again, so a linked parent of that new path fails before duplicity.
          ${checkBackupPaths}
        '';
        postStart = ''
          if [[ -e $RUNTIME_DIRECTORY/failed-dumps ]]; then
            echo "The backup has no current dump of these databases:"
            cat "$RUNTIME_DIRECTORY/failed-dumps"
            exit 1
          fi
        '';
        serviceConfig = {
          # Run postStart after the backup has finished
          Type = "oneshot";
          RuntimeDirectory = "duplicity";
          # Invalidate old snapshots inside duplicity's read-only
          # sandbox. The staging directories may not exist before the first backup.
          ReadWritePaths = optional mint.enable "-${mintBackupDir}"
            ++ optional barkd.enable "-${barkdBackupDir}"
            ++ optional orchard.enable "-${orchardBackupDir}";
        };
      };

      systemd.tmpfiles.rules = optional backupWallets
        "d '${walletBackupDir}' 0700 ${bitcoind.user} ${bitcoind.group} - -"
        # Both mount namespaces need the directory before the first backup.
        ++ optional orchard.enable "d ${orchardBackupDir} 0700 ${orchard.user} ${orchard.group} - -";

      # Only the backup unit needs access among the units running as Orchard.
      systemd.services.orchard = mkIf orchard.enable {
        serviceConfig.InaccessiblePaths = [ orchardBackupDir ];
      };
      systemd.services.orchard-proxy = mkIf (orchard.enable && !config.nix-bitcoin.netns-isolation.enable) {
        serviceConfig.InaccessiblePaths = [ orchardBackupDir ];
      };

      systemd.services.barkd-backup = mkIf barkd.enable {
        description = "Copy the Bark wallet's mnemonic and database for the backup";
        path = [ pkgs.sqlite ];
        script = ''
          dataDir=${escapeShellArg (dataPath barkd.dataDir)}
          db=$dataDir/db.sqlite
          mnemonic=$dataDir/mnemonic
          current=$STATE_DIRECTORY/current
          next=$STATE_DIRECTORY/.next
          # A backup must not take an old or partial copy for current
          rm -rf -- "$current" "$next"
          fail() {
            rm -rf -- "$next"
            echo "$1" >&2
            exit 1
          }
          # The checks below can't tell a missing file from one that they can't reach
          if [[ ! -d $dataDir || ! -x $dataDir ]]; then
            fail "barkd can't access its data dir $dataDir."
          fi
          # A complete wallet has both a mnemonic and a database, see ./barkd.nix
          if [[ -e $dataDir/wallet-create.done && ! -e $mnemonic ]]; then
            fail "barkd hasn't finished moving a new Bark wallet into $dataDir. It does on its next start."
          fi
          if [[ ! -e $db ]]; then
            if [[ -e $mnemonic ]]; then
              fail "The Bark wallet has a mnemonic, but no database $db."
            fi
            # Without a wallet there is nothing to copy, and sqlite3 would create the file
            exit 0
          fi
          if [[ ! -r $mnemonic || ! -s $mnemonic ]]; then
            fail "The Bark wallet has a database, but no readable mnemonic $mnemonic."
          fi
          mkdir -- "$next"
          cp -- "$mnemonic" "$next/mnemonic"
          # `VACUUM INTO` writes a consistent copy in one read transaction, which
          # waits for a running write of barkd
          sqlite3 -bail "$db" '.timeout 60000' "VACUUM INTO '$next/db.sqlite'"
          # Bark can't open a wallet without its properties, e.g. a database that
          # it created for a mnemonic alone
          if [[ $(sqlite3 -readonly -bail "$next/db.sqlite" 'SELECT count(*) FROM bark_properties') != 1 ]]; then
            fail "The Bark wallet database $db has no wallet properties."
          fi
          # Bark refuses to open a database with the mnemonic of another wallet. The
          # wallet can change between the two copies, e.g. during a restore.
          fingerprint=$(sqlite3 -readonly -bail "$next/db.sqlite" 'SELECT fingerprint FROM bark_properties')
          if ! expected=$(${barkd.fingerprintTool} < "$next/mnemonic") || [[ ! $fingerprint || $expected != "$fingerprint" ]]; then
            fail "The Bark wallet mnemonic $mnemonic doesn't belong to the database $db."
          fi
          mv -T -- "$next" "$current"
        '';
        serviceConfig = nbLib.defaultHardening // {
          Type = "oneshot";
          User = barkd.user;
          Group = barkd.group;
          StateDirectory = "barkd-backup";
          StateDirectoryMode = "0700";
          UMask = "0077";
          # sqlite3 rolls back a transaction that an interrupted barkd left in the
          # database, like barkd itself does on its next start
          ReadWritePaths = [ (nbLib.unitPath barkd.dataDir) ];
          PrivateNetwork = true;
          RestrictAddressFamilies = "AF_UNIX";
        };
      };

      systemd.services.orchard-backup = mkIf orchard.enable {
        description = "Copy Orchard's database and settings key for the backup";
        path = [ pkgs.sqlite pkgs.diffutils ];
        script = ''
          # sqlite3 runs commands from `~/.sqliterc`
          export HOME=/var/empty
          current=$STATE_DIRECTORY/current
          next=$STATE_DIRECTORY/.next
          rm -rf -- "$current" "$next"
          cd -- ${escapeShellArg (dataPath orchard.dataDir)}
          shopt -s nullglob
          for file in orchard.db crypto.key orchard.db-*; do
            # A single check, because Orchard can create or remove its journal at any time
            type=$(stat -c %F -- "$file" 2>/dev/null) || continue
            if [[ $type != regular* ]]; then
              echo "Expected a regular file at $PWD/$file." >&2
              exit 1
            fi
          done
          # Orchard creates both at its first start
          if [[ ! -s orchard.db || ! -s crypto.key ]]; then
            echo "Orchard needs both orchard.db and crypto.key for a backup." >&2
            exit 1
          fi
          mkdir -- "$next"
          # `cmp` below fails for a larger file, which could stall the backup
          head -c 4096 -- crypto.key > "$next/crypto.key"
          # If the database vanishes after the check, fail instead of creating an empty one
          sqlite3 -bail 'file:orchard.db?mode=rw' '.timeout 60000' "VACUUM INTO '$next/orchard.db'"
          cmp -- crypto.key "$next/crypto.key"
          mv -T -- "$next" "$current"
        '';
        # Don't keep a partial copy after a failure or timeout
        postStop = ''
          rm -rf -- "$STATE_DIRECTORY/.next"
        '';
        serviceConfig = nbLib.defaultHardening // {
          Type = "oneshot";
          User = orchard.user;
          Group = orchard.group;
          # A file can change after the type check. Bound the whole copy,
          # allowing for SQLite's one-minute busy timeout.
          TimeoutStartSec = "2min";
          StateDirectory = "orchard-backup";
          StateDirectoryMode = "0700";
          UMask = "0077";
          ReadWritePaths = [ (nbLib.unitPath (dataPath orchard.dataDir)) ];
          PrivateNetwork = true;
          RestrictAddressFamilies = "AF_UNIX";
        };
      };

      systemd.services.bitcoind-wallet-backup = mkIf backupWallets {
        description = "Copy the loaded bitcoind wallets for the backup";
        enable = localBitcoind;
        script = backupWalletsScript;
        serviceConfig = nbLib.defaultHardening // {
          Type = "oneshot";
          User = bitcoind.user;
          Group = bitcoind.group;
          ReadWritePaths = [ walletBackupDir ];
          # The unit only talks to bitcoind. `localhost` covers an RPC address like 0.0.0.0.
          IPAddressAllow = [ "localhost" ]
            ++ optional (nbLib.isIPAddress bitcoind.rpc.address)
              (nbLib.address bitcoind.rpc.address);
        };
      };

      # Keep starts queued in systemd until the snapshot job finishes, including
      # on failure or cancellation. A later stop can cancel a pending start.
      systemd.services.cdk-mintd = mkIf mint.enable {
        after = [ "cdk-mintd-backup.service" ];
      };

      systemd.services.cdk-mintd-backup = mkIf mint.enable {
        description = "Stage consistent CDK mint data and signing secrets for backup";
        # It reads the mint seed as the mint user. krops stops setup-secrets, and so the
        # target, and the switch then restarts setup-secrets alone. So start after both.
        # A timer starts this, so it doesn't want the target, see ./charge-lnd.nix
        after = [ "nix-bitcoin-secrets.target" "setup-secrets.service" ];
        path = [ config.systemd.package pkgs.util-linux pkgs.gnutar ];
        script = ''
          export HOME=/var/empty
          umask 077
          # A failed run must not leave yesterday's copy looking current.
          rm -rf -- "$STATE_DIRECTORY/current" "$STATE_DIRECTORY/.next"
          ${optionalString config.nix-bitcoin.setupSecrets ''
            # krops stops setup-secrets in a deploy, see ./deployment/krops.nix. Before the
            # switch reloads systemd, a start of it runs the old script, which fails on a
            # removed secret and leaves the secrets dir closed. So wait until the switch
            # has run the new one. One deadline bounds both waits for an inactive or failed
            # one, then go on as before. A job holds the dir closed, so wait for it in any case.
            deadline=$((SECONDS + ${toString setupSecretsWaitSec}))
            waitForSetupSecrets() {
              local state
              # Read the state first, so that a job starting in between shows in list-jobs
              while state=$(systemctl is-active setup-secrets.service)
                    [[ -n $(systemctl list-jobs --no-legend setup-secrets.service) ]] ||
                    { [[ $state != active ]] && ((SECONDS < deadline)); }; do
                sleep 0.1
              done
            }
            # Before the mint's restart below can start the old script
            waitForSetupSecrets
          ''}
          # Recheck until all mint processes, including ExecStopPost, are gone.
          # A try-restart may become a no-op if the mint starts shutting down
          # between the state check and the transaction. Retry after transitions
          # instead of waiting forever for a newly active mint to stop itself.
          while true; do
            state=$(systemctl is-active cdk-mintd.service) || true
            case $state in
              active|activating|reloading)
                # Submit both halves together so cancellation cannot lose the
                # restart. Never replace conflicting jobs: they may include a
                # start or reload that must survive.
                # A completed stop remains stopped; pending stops take priority.
                # try-restart silently succeeds without a job for masked units.
                if [[ $(systemctl show -P LoadState cdk-mintd.service) == masked ]] ||
                   ! systemctl try-restart --no-block --job-mode=fail cdk-mintd.service; then
                  # A running but masked mint cannot restart, but can be stopped
                  # and copied. Have systemd atomically reject conflicting jobs,
                  # including starts/reloads arriving after the failed restart.
                  systemctl stop --no-block --job-mode=fail cdk-mintd.service || true
                fi
                ;;
              deactivating) ;; # Wait for an existing stop, without restarting it.
              # Starts queued behind this snapshot remain systemd jobs.
              inactive|failed) break ;;
              *) echo "Error: cdk-mintd is $state" >&2; exit 1 ;;
            esac
            sleep 0.1
          done
          ${optionalString config.nix-bitcoin.setupSecrets ''
            # krops can stop setup-secrets after the wait above, and then the mint's restart
            # starts it. Wait while it holds the secrets dir closed and, if it ran the old
            # script and failed, for the switch's new run.
            waitForSetupSecrets
          ''}

          mkdir "$STATE_DIRECTORY/.next"
          # Read the secrets before the long copy below. A deploy can start during the
          # copy, and setup-secrets then holds the secrets dir closed.
          ${asMint} \
            cat -- ${escapeShellArg mint.seedFile} > "$STATE_DIRECTORY/.next/seed"
          test -s "$STATE_DIRECTORY/.next/seed"
          ${optionalString mint.onchain.enable ''
            ${asMint} \
              cat -- ${escapeShellArg mint.onchain.mnemonicFile} > "$STATE_DIRECTORY/.next/bdk-mnemonic"
            test -s "$STATE_DIRECTORY/.next/bdk-mnemonic"
          ''}
          # The mint can write its data dir, so root must not traverse it.
          # tar preserves symlinks without following them; the only files root
          # writes have fixed names inside its own private staging directory.
          ${asMint} \
            tar --sparse -C ${escapeShellArg mint.dataDir} -cf - . > "$STATE_DIRECTORY/.next/data.tar"
          cp ${mintBackupManifest} "$STATE_DIRECTORY/.next/manifest.json"
          date --iso-8601=seconds > "$STATE_DIRECTORY/.next/created-at"
          mv -T "$STATE_DIRECTORY/.next" "$STATE_DIRECTORY/current"
        '';
        # Runs on success, failure and cancellation, even if the main script
        # was killed. The pending start remains under systemd's control, so
        # cleanup never overrides a stop requested during the snapshot.
        postStop = ''
          rm -rf -- "$STATE_DIRECTORY/.next"
        '';
        serviceConfig = nbLib.defaultHardening // {
          Type = "oneshot";
          StateDirectory = "cdk-mintd-backup";
          StateDirectoryMode = "0700";
          UMask = "0077";
          TimeoutStartSec = "15min";
          PrivateNetwork = true;
          RestrictAddressFamilies = "AF_UNIX";
          # Drop to the real mint uid/gid for every read of mint-owned files.
          PrivateUsers = false;
          CapabilityBoundingSet = [ "CAP_SETUID" "CAP_SETGID" ];
        };
      };

      services.postgresqlBackup = {
        enable = mkIf (cfg.postgresqlDatabases != []) true;
        databases = cfg.postgresqlDatabases;
      };

      nix-bitcoin.secrets.backup-encryption-env = {
        user = "root";
        # A supplied env file may set nothing, e.g. with duplicity's `--no-encryption`
        allowEmpty = true;
      };
      nix-bitcoin.generateSecretsCmds.backups = ''
        makePasswordSecret backup-encryption-password
        if [[ backup-encryption-password -nt backup-encryption-env ]]; then
           backupPassphrase=$(<backup-encryption-password)
           if [[ ! $backupPassphrase ]]; then
             echo "Error: Secret file 'backup-encryption-password' contains no passphrase" >&2
             exit 1
           fi
           writeSecret backup-encryption-env echo "PASSPHRASE=$backupPassphrase"
        fi
      '';

      # The nbxplorer database holds the private keys of BTCPay hot wallets
      services.backups.postgresqlDatabases = mkIf config.services.btcpayserver.enable [
        "btcpaydb"
        "nbxplorer"
      ];
    };
}
