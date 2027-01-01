{ config, lib, pkgs, ... }:

with lib;
let
  options.services.clightning.replication = {
    enable =  mkOption {
      type = types.bool;
      default = false;
      description = ''
        Enable live replication of the Core Lightning database.
        This prevents losing off-chain funds when the primary wallet file becomes
        inaccessible.

        For setting the destination, you can either define option `sshfs.destination`
        or `local.directory`.

        The replica filename is `lightningd-signet.sqlite3` on signet,
        `lightningd-testnet4.sqlite3` on testnet4, and `lightningd.sqlite3` on
        mainnet and regtest. Use separate destinations for mainnet and regtest.
        With `encrypt`, the destination holds a `lightningd-db` directory
        containing the encrypted files and gocryptfs metadata.

        See also: https://docs.corelightning.org/docs/backup
      '';
    };
    sshfs = {
      destination = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "user@10.0.0.1:directory";
        description = ''
          The SSH destination for which a SSHFS will be mounted.
          `directory` is relative to the home of `user`.

          An SSH key is automatically generated and stored in file
          `$secretsDir/clightning-replication-ssh-key`.
          The SSH server must allow logins via this key.
          I.e., the `authorized_keys` file of `user` must contain
          `$secretsDir/clightning-replication-ssh-key.pub`.

          The host key of the SSH server must be known in advance, e.g. via
          `programs.ssh.knownHosts`. Otherwise mounting fails.
          Don't set `StrictHostKeyChecking=no` in `sshOptions`: it allows any
          host on the network path to impersonate the server and receive the
          replicated database.
        '';
      };
      port = mkOption {
        type = config.nix-bitcoin.lib.types.nonZeroPort;
        default = 22;
        description = "SSH port of the remote server.";
      };
      sshOptions = mkOption {
        type = with types; listOf str;
        default = [ "reconnect" "ServerAliveInterval=50" ];
        description = "SSH options used for mounting the SSHFS.";
      };
      retryTimeout = mkOption {
        type = types.ints.unsigned;
        default = 300;
        description = ''
          Maximum time in seconds per mount-unit start during which
          `clightning-replication-mounts` starts SSHFS mount retries (with
          backoff from 5 s up to 1 min, and a hard
          ${toString sshfsAttemptTimeout} s limit per attempt) before failing.
          No new attempt starts once this deadline has passed, so the SSHFS
          attempts in one mount-unit start take up to `retryTimeout` plus one
          attempt of up to ${toString sshfsAttemptTimeout} s (the wait for
          `network-online.target` comes before it, and `gocryptfs` setup with
          `encrypt` comes after it). A boot or a deploy that starts or restarts
          the mount unit waits for that time while the target is unreachable.
          Set to `0` to try once (up to ${toString sshfsAttemptTimeout} s)
          without retrying.
        '';
      };
    };
    local = {
      directory = mkOption {
        type = types.nullOr types.path;
        # A path literal in a string would copy the replica into the Nix store
        apply = mapNullable toString;
        default = null;
        example = "/var/backup/clightning";
        description = ''
          This option can be specified instead of `sshfs.destination` to enable
          replication to a local directory.

          If `local.setupDirectory` is disabled, the directory
            - must already exist when `clightning.service` (or `clightning-replication-mounts.service`
              if `encrypt` is `true`) starts.
            - must have write permissions for the `clightning` user.

          This option is also useful if you want to use a custom remote destination,
          like a NFS or SMB share.

          `clightning.service` requires the mounts for this directory, and so does
          `clightning-replication-mounts.service` if `encrypt` is `true`. They don't
          start while a mount is missing. systemd can only wait for the mounts it
          knows, so declare the disk or share in `fileSystems`. It also doesn't
          follow symlinks, so set this to the mount point or a directory below it.
        '';
      };
      setupDirectory = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Create `local.directory` if it doesn't exist and set write permissions
          for the `clightning` user.
        '';
      };
    };
    encrypt = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Whether to encrypt the replicated database with gocryptfs.
        The encryption password is automatically generated and stored
        in file {file}`$secretsDir/clightning-replication-password`.
      '';
    };
  };

  cfg = config.services.clightning.replication;
  inherit (config.services) clightning;

  secretsDir = config.nix-bitcoin.secretsDir;
  replicaFiles = import ./clightning-replica-files.nix;
  inherit (clightning) user group;

  useSshfs = cfg.sshfs.destination != null;
  useMounts = useSshfs || cfg.encrypt;
  # Hard per-attempt time limit for sshfs (SIGTERM at 55 s, SIGKILL 5 s later)
  # so a blackholed port or stalled SSH handshake cannot consume the whole
  # retry window unless `retryTimeout` is shorter than one attempt.
  sshfsKillGrace = 5;
  sshfsAttemptTimeout = 60;

  # Lazily detach leftover or dead FUSE mounts (including stacked mounts)
  # before mkdir, after a failed SSHFS attempt, and in postStop.
  unmountHelper = ''
    isMounted() {
      ${pkgs.util-linux}/bin/findmnt --nocanonicalize --mountpoint "$1" > /dev/null \
        || ${pkgs.util-linux}/bin/findmnt --mountpoint "$1" > /dev/null
    }
    unmountLazy() {
      local mountpoint="$1"
      for _ in 1 2 3 4 5; do
        if ! isMounted "$mountpoint"; then
          return 0
        fi
        fusermount3 -u -z "$mountpoint" || true
      done
      if isMounted "$mountpoint"; then
        echo "Error: Failed to unmount FUSE mount at $mountpoint" >&2
        return 1
      fi
      return 0
    }
  '';

  # SSH option names and values are case-insensitive
  disablesHostKeyCheck = any (option:
    elem (toLower (replaceStrings [ " " ] [ "" ] option))
      [ "stricthostkeychecking=no" "stricthostkeychecking=off" ]
  ) (concatMap (splitString ",") cfg.sshfs.sshOptions);

  localDir = cfg.local.directory;
  mountsDir = "/var/cache/clightning-replication";
  sshfsDir = "${mountsDir}/sshfs";
  plaintextDir = "${mountsDir}/plaintext";
  destDir =
    if cfg.encrypt then
      plaintextDir
    else if useSshfs then
      sshfsDir
    else
      localDir;

  # systemd splits these path settings at whitespace, unquotes the words and
  # expands `%` specifiers. So quote the path, which keeps it as one word.
  unitPath = path: ''"${replaceStrings [ "\\" "\"" "%" ] [ "\\\\" "\\\"" "%%" ] path}"'';

  # Without the mount, the replica would land on the filesystem below the mount
  # point, usually the primary disk. systemd can only wait for the mounts it
  # knows, like `fileSystems` entries.
  localDirMounts = optionalAttrs (localDir != null) {
    RequiresMountsFor = [ (unitPath localDir) ];
  };
  # At boot, tmpfiles can run before a `nofail` mount like the one in the docs.
  # So the unit that writes the local dir first also takes away write access of
  # the group and others, as the clightning user, once systemd has mounted it.
  # That also works on a share where root can't chmod. It clears the setgid bit
  # like tmpfiles does, because `RestrictSUIDSGID` refuses a chmod that keeps it.
  # `:` keeps systemd from expanding `$` in the path, and `-` starts the unit as
  # before when the dir belongs to another user.
  setsLocalDirMode = localDir != null && cfg.local.setupDirectory;
  localDirMode = mkBefore [ "-:${pkgs.coreutils}/bin/chmod ug-s,go-w ${unitPath localDir}" ];
in {
  inherit options;

  config = mkIf cfg.enable {
    assertions = [
      { assertion = useSshfs || (localDir != null);
        message = ''
          services.clightning.replication: One of `sshfs.destination` or
          `local.directory` must be set.
        '';
      }
      { assertion = !useSshfs || (localDir == null);
        message = ''
          services.clightning.replication: Only one of `sshfs.destination` and
          `local.directory` must be set.
        '';
      }
    ];

    warnings = optional (useSshfs && disablesHostKeyCheck) ''
      services.clightning.replication.sshfs.sshOptions disables SSH host key checking
      (`StrictHostKeyChecking`). Any host on the network path can impersonate the
      replication server and receive the Core Lightning database${optionalString (!cfg.encrypt) " in plaintext"}.
      Pin the server's host key with `programs.ssh.knownHosts` instead.
    '';

    programs.fuse.enable = mkIf useMounts true;
    environment.systemPackages = optionals cfg.encrypt [ pkgs.gocryptfs ];

    # Only clightning writes the replica and the mount points. Like the data dir,
    # the group can read these dirs but not write them. The rule for `mountsDir`
    # sets its mode on a switch even while clightning-replication-mounts is stopped.
    systemd.tmpfiles.rules = optional (localDir != null && cfg.local.setupDirectory)
      "d '${localDir}' 0750 ${user} ${group} - -"
      ++ optional useMounts "d '${mountsDir}' 0750 ${user} ${group} - -";

    services.clightning.wallet = let
      mainDB = "${clightning.networkDir}/lightningd.sqlite3";
      replicaDB = "${destDir}/${replicaFiles.${config.services.bitcoind.network}}";
    in "sqlite3://${mainDB}:${replicaDB}";

    systemd.services.clightning = {
      bindsTo = mkIf useMounts [ "clightning-replication-mounts.service" ];
      unitConfig = localDirMounts;
      # With `encrypt`, clightning writes to gocryptfs, and clightning-replication-mounts
      # writes the local dir
      serviceConfig.ExecStartPre = mkIf (setsLocalDirMode && !cfg.encrypt) localDirMode;
      serviceConfig.ReadWritePaths = [
        # We can't simply set `destDir` here because it might point to
        # a FUSE mount.
        # FUSE mounts can only be set up as `ReadWritePaths` by systemd when they
        # are accessible by root.
        # But FUSE mounts are only accessible by the mounting user and
        # not by root.
        # (This could be circumvented by FUSE-mounting `destDir` with option `allow_other`,
        # but this would grant access to all users.)
        (if useMounts then mountsDir else unitPath localDir)
      ];
    };

    systemd.services.clightning-replication-mounts = mkIf useMounts {
      requiredBy = [ "clightning.service" ];
      before = [ "clightning.service" ];
      wants = [ "nix-bitcoin-secrets.target" ] ++ optional useSshfs "network-online.target";
      after = [ "nix-bitcoin-secrets.target" ] ++ optional useSshfs "network-online.target";
      # gocryptfs writes the encrypted replica to `localDir`
      unitConfig = localDirMounts;
      # Keep mounts alive when clightning stops or crashes. StopPropagatedFrom
      # would stop them after a crash, propagating a stop back through clightning's
      # Requires/BindsTo dependencies and cancelling its automatic restart.
      path = [
        # Includes the SUID-wrapped `fusermount3` binary which enables FUSE
        # mounting and unmounting for non-root users
        "/run/wrappers"
      ] ++ optionals cfg.encrypt [
        # Includes `logger`, required by gocryptfs
        pkgs.util-linux
      ];

      script = unmountHelper +
        optionalString cfg.encrypt ''
          unmountLazy ${plaintextDir}
        '' +
        optionalString useSshfs ''
          unmountLazy ${sshfsDir}
          mkdir -p ${sshfsDir}
          # Retry inside the start so clightning's start job stays queued and
          # `systemctl stop clightning` cancels it without extra hooks. Measure
          # elapsed time from /proc/uptime so clock jumps and integer-second
          # rounding cannot cut the retry window short.
          nowMs() {
            local up s cs
            read -r up _ < /proc/uptime
            s=''${up%.*}
            cs=''${up#*.}
            echo $(( 10#$s * 1000 + 10#$cs * 10 ))
          }
          startMs=$(nowMs)
          deadlineMs=$(( startMs + ${toString cfg.sshfs.retryTimeout} * 1000 ))
          delay=5
          maxDelay=60
          attempt=0
          while true; do
            if (( attempt > 0 )); then
              now=$(nowMs)
              if (( now >= deadlineMs )); then
                echo "Error: SSHFS mount did not succeed within ${toString cfg.sshfs.retryTimeout}s" >&2
                exit 1
              fi
            fi
            attempt=$(( attempt + 1 ))
            echo "SSHFS mount attempt $attempt" >&2
            if ${pkgs.coreutils}/bin/timeout -k ${toString sshfsKillGrace}s ${toString (sshfsAttemptTimeout - sshfsKillGrace)}s \
              ${pkgs.sshfs}/bin/sshfs ${cfg.sshfs.destination} -p ${toString cfg.sshfs.port} ${sshfsDir} \
              -o ${builtins.concatStringsSep "," ([
                "IdentityFile='${secretsDir}'/clightning-replication-ssh-key"
              ] ++ cfg.sshfs.sshOptions)}; then
              if isMounted ${sshfsDir}; then
                break
              fi
              echo "SSHFS exited 0 but ${sshfsDir} is not mounted" >&2
            fi
            unmountLazy ${sshfsDir}
            now=$(nowMs)
            remainingMs=$(( deadlineMs - now ))
            if (( remainingMs <= 1000 )); then
              echo "Error: SSHFS mount did not succeed within ${toString cfg.sshfs.retryTimeout}s" >&2
              exit 1
            fi
            sleepSec=$delay
            maxSleepSec=$(( (remainingMs - 1) / 1000 ))
            if (( sleepSec > maxSleepSec )); then
              sleepSec=$maxSleepSec
            fi
            echo "SSHFS mount failed, retrying in ''${sleepSec}s..." >&2
            sleep "$sleepSec"
            delay=$(( delay * 2 ))
            if (( delay > maxDelay )); then
              delay=$maxDelay
            fi
          done
        '' +
        optionalString cfg.encrypt ''
          cipherDir="${if useSshfs then sshfsDir else localDir}/lightningd-db"
          mkdir -p "$cipherDir" ${plaintextDir}
          gocryptfs=(${pkgs.gocryptfs}/bin/gocryptfs -passfile '${secretsDir}/clightning-replication-password')
          # 1. init
          if [[ ! -e $cipherDir/gocryptfs.conf ]]; then
            "''${gocryptfs[@]}" -init "$cipherDir"
          fi
          # 2. mount
          "''${gocryptfs[@]}" "$cipherDir" ${plaintextDir}
        '';

      postStop = unmountHelper + ''
        failed=0
      '' +
        optionalString cfg.encrypt ''
          unmountLazy ${plaintextDir} || failed=1
        '' +
        optionalString useSshfs ''
          unmountLazy ${sshfsDir} || failed=1
        '' + ''
          exit "$failed"
        '';

      serviceConfig = {
        ExecStartPre = mkIf setsLocalDirMode localDirMode;
        CacheDirectory = "clightning-replication";
        CacheDirectoryMode = "750";
        User = user;
        RemainAfterExit = "yes";
        Type = "oneshot";
      };
    };

    nix-bitcoin = mkMerge [
      (mkIf useSshfs {
        secrets.clightning-replication-ssh-key = {
          inherit user;
          permissions = "400";
        };
        generateSecretsCmds.clightning-replication-ssh-key = let
          key = "clightning-replication-ssh-key";
          sshKeygen = "${pkgs.openssh}/bin/ssh-keygen";
        in ''
          if isAbsent ${key}; then
            # ssh-keygen writes the files itself and won't replace them, so let
            # it write into a new temp dir. The secrets umask has no x bit for dirs.
            keyDir=$(umask 077 && mktemp -d -- ${key}.XXXXXX)
            if ! ${sshKeygen} -t ed25519 -q -N "" -C "" -f "$keyDir/key"; then
              rm -rf -- "$keyDir"
              exit 1
            fi
            syncedRename "$keyDir/key" ${key}
            rm -rf -- "$keyDir"
          fi
          checkKey ${key} \
            "SSHFS replication until the replication server authorizes the new public key"
          # Derive the public key on every run, so that it always matches. This
          # works only for an unencrypted private key. Other identities, such as an
          # encrypted key or a public key whose private key is in an SSH agent, keep
          # their `.pub`.
          # ssh-keygen rejects a key that others can read. Setup sets the declared
          # mode afterwards anyway.
          chmod go= ${key}
          if sshPub=$(${sshKeygen} -y -P "" -f ${key} 2>/dev/null) \
             && [[ $(cut -d' ' -f1,2 ${key}.pub 2>/dev/null) != $(cut -d' ' -f1,2 <<< "$sshPub") ]]; then
            writeSecret ${key}.pub echo "$sshPub"
          fi
        '';
      })

      (mkIf cfg.encrypt {
        secrets.clightning-replication-password.user = user;
        generateSecretsCmds.clightning-replication-password = ''
          makePasswordSecret clightning-replication-password
        '';
      })
    ];
  };
}
