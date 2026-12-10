{ config, lib, pkgs, ... }:

# Custom lnd macaroons, created by lnd-create-macaroons each time lnd starts.
#
# Each macaroon has its own root key, so that changing or removing the
# macaroon revokes its old copies. The root key IDs are tagged "nb" (0x6e62)
# in their top 16 bits. lnd-create-macaroons deletes every root key in this
# range that no configured macaroon uses.

with lib;
let
  options.services.lnd.macaroons = mkOption {
    default = {};
    type = with types; attrsOf (submodule ({ name, config, ... }: {
      options = {
        user = mkOption {
          type = types.str;
          description = "User who owns the macaroon. Only this user can read it.";
        };
        permissions = mkOption {
          type = types.str;
          example = ''
            {"entity":"info","action":"read"},{"entity":"onchain","action":"read"}
          '';
          description = ''
            List of granted macaroon permissions.
            lnd's start fails when lnd lacks the RPC of a `uri` permission.
          '';
        };
        optionalPermissions = mkOption {
          type = types.str;
          default = "";
          example = ''
            {"entity":"uri","action":"/walletrpc.WalletKit/ListUnspent"}
          '';
          description = ''
            List of `uri` permissions that the macaroon gets only when lnd has their RPC.
            Some RPCs, like those of `walletrpc`, exist only when lnd's package has
            their build tag. When lnd lacks the RPC, the macaroon doesn't get the
            permission, and lnd's start logs a warning.
          '';
        };
        rootKeyId = mkOption {
          type = types.str;
          readOnly = true;
          default = macaroonRootKeyId name config;
          defaultText = literalMD "Derived from the name, user and both lists of permissions";
          description = ''
            The ID of the macaroon's own lnd root key.
            A change of the name, user, permissions or optional permissions gives
            a new ID, which revokes the copies of the previous macaroon.
          '';
        };
      };
    }));
    description = ''
      Extra macaroons, created at {file}`/run/lnd/<name>.macaroon` when lnd starts.
    '';
  };

  cfg = config.services.lnd;
  nbLib = config.nix-bitcoin.lib;

  macaroonIdTag = "6e62";
  macaroonIdRange = {
    first = toString (fromHexString "${macaroonIdTag}000000000000");
    last = toString (fromHexString "${macaroonIdTag}ffffffffffff");
  };

  # Sorted and without duplicates, so that equivalent definitions get the same ID.
  # null unless the permissions are a list of {entity, action} strings.
  # lncli takes them as `entity:action`, so neither may contain a colon.
  canonicalPermissions = permissions: let
    parsed = builtins.fromJSON "[${permissions}]";
    isPermission = p: isAttrs p && attrNames p == [ "action" "entity" ]
      && isString p.entity && isString p.action && !hasInfix ":" (p.entity + p.action);
    before = a: b: if a.entity == b.entity then a.action < b.action else a.entity < b.entity;
  in if all isPermission parsed then sort before (unique parsed) else null;

  # The same definition keeps its ID, so lnd reuses its root key and the copies
  # stay valid across restarts. Without optional permissions, a macaroon keeps the
  # ID that earlier versions gave it. IDs carry 48 bits of the hash, so two
  # definitions can be crafted to collide, but only by whoever writes both of them.
  macaroonRootKeyId = name: { user, permissions, optionalPermissions, ... }: let
    optionalOnes = canonicalPermissions optionalPermissions;
    hash = builtins.hashString "sha256" (concatStringsSep "\n" ([
      "bitcoinix-macaroon-v1" name user (builtins.toJSON (canonicalPermissions permissions))
    ] ++ optional (optionalOnes != []) (builtins.toJSON optionalOnes)));
  in toString (fromHexString (macaroonIdTag + substring 0 12 hash));
  rootKeyIds = mapAttrsToList (_: macaroon: macaroon.rootKeyId) cfg.macaroons;

  # As lncli takes them: `entity:action`
  lncliPermissions = permissions: map (p: "${p.entity}:${p.action}") (canonicalPermissions permissions);

  # lnd refuses to bake a `uri` permission for an RPC that it doesn't register, and
  # a package built without a subserver's build tag, like `walletrpc`, doesn't
  # register the subserver's RPCs. Only for optional permissions does the script
  # ask lnd for its RPCs. A required permission of an RPC that lnd lacks fails it.
  optionalOnly = macaroon: subtractLists (lncliPermissions macaroon.permissions)
    (lncliPermissions macaroon.optionalPermissions);
  hasOptionalPermissions = any (macaroon: optionalOnly macaroon != []) (attrValues cfg.macaroons);
  # Under the script's `set -eo pipefail`, each error here fails the start:
  # no process substitution hides one.
  keepRegistered = ''
    # The RPCs that lnd registers
    rpcs=$(lncli listpermissions | head -c 1048576 |
      ${jq} -nr -f ${./lnd-macaroons/registered-rpcs.jq})
    declare -A registered=()
    while IFS= read -r rpc; do
      registered[$rpc]=1
    done <<< "$rpcs"
    # Usage: keepRegistered <name> <uri:rpc>...
    # Sets `kept` to the permissions whose RPC lnd registers, and warns about the others
    keepRegistered() {
      local name=$1 permission
      shift
      kept=()
      for permission in "$@"; do
        if [[ ''${registered[''${permission#uri:}]-} ]]; then
          kept+=("$permission")
        else
          echo "Warning: Macaroon $name doesn't get optional permission $permission," \
            "because lnd doesn't register this RPC. lnd's package may lack the RPC's build tag." >&2
        fi
      done
    }
  '';
  bakeMacaroon = name: macaroon: let
    bake = "bake ${escapeShellArgs ([ name macaroon.user macaroon.rootKeyId ]
      ++ lncliPermissions macaroon.permissions)}";
  in if optionalOnly macaroon == [] then ''
    ${bake}
  '' else ''
    keepRegistered ${escapeShellArgs ([ name ] ++ optionalOnly macaroon)}
    ${bake} "''${kept[@]}"
  '';

  jq = "${pkgs.jq}/bin/jq";
  runuser = "${pkgs.util-linux}/bin/runuser";
  # Where lncli looks for profiles: the lnd user's home from the passwd entry
  lncliDir = "${config.users.users.${cfg.user}.home}/.lncli";
  systemctl = "${config.systemd.package}/bin/systemctl";
  lncliAsLnd = "${runuser} -u ${cfg.user} -- ${cfg.package}/bin/lncli --profile="
    + " --rpcserver ${escapeShellArg cfg.rpcEndpoint} --tlscertpath '${cfg.certPath}'";

  # systemd sees lnd as started before lnd starts its server, which lnd does
  # once its chain has synced. A SIGTERM while the server starts makes lnd panic.
  # So the restart waits for the server, but only for about this long, as a node
  # can sync for days while the streams opened with the deleted root keys stay
  # open. Before its chain has synced, lnd stops cleanly.
  serverStartTimeoutSec = 60;

  # Restarts lnd after deleting stale root keys, unless lnd was stopped meanwhile.
  # `--job-mode=fail` keeps a queued stop from being replaced by the restart.
  # Fail closed: if the restart fails while the old lnd process still runs, stop
  # lnd, as the streams opened with the deleted root keys may still be open.
  # Each start gives lnd a new InvocationID, so the old process still runs if lnd
  # is active with the ID from before the restart. Otherwise the old process is
  # gone or already stopping, for example when only the new start failed. Then
  # `Restart=` starts lnd again, and a stop would cancel that.
  restartLnd = nbLib.script "lnd-restart-after-macaroon-cleanup" ''
    invocation=$(${systemctl} show -P InvocationID lnd.service)
    # True only when systemd reports another invocation of lnd. A failed read
    # counts as no change, so that it can't skip the restart.
    changed() {
      local now
      now=$(${systemctl} show -P InvocationID lnd.service) &&
        [[ $invocation && $now && $now != "$invocation" ]]
    }
    # `lncli state` needs no macaroon
    serverIsActive() {
      ${pkgs.coreutils}/bin/timeout -k 5 10 ${lncliAsLnd} state 2>/dev/null |
        ${pkgs.coreutils}/bin/head -c 4096 | ${jq} -e '.state == "SERVER_ACTIVE"' >/dev/null
    }
    # Seconds since boot. Unlike the wall clock, NTP doesn't step them.
    read -r up _ < /proc/uptime
    deadline=$(( ''${up%.*} + ${toString serverStartTimeoutSec} ))
    # Wait only while the same lnd process runs without a queued job, like a
    # stop. Otherwise `try-restart` below decides.
    while ! changed && ${systemctl} is-active --quiet lnd.service &&
      [[ -z $(${systemctl} list-jobs --no-legend lnd.service) ]] && ! serverIsActive; do
      read -r up _ < /proc/uptime
      if (( ''${up%.*} > deadline )); then
        echo "lnd's server didn't start in ${toString serverStartTimeoutSec} s. Restart lnd now."
        break
      fi
      ${pkgs.coreutils}/bin/sleep 1
    done
    # The old process is gone, and with it the streams of the deleted root keys
    changed && exit 0
    if ! ${systemctl} try-restart --job-mode=fail lnd.service; then
      if [[ $(${systemctl} show -P InvocationID lnd.service) == "$invocation" ]] &&
        ${systemctl} is-active --quiet lnd.service; then
        echo "Failed to restart lnd after deleting macaroon root keys. Stop lnd." >&2
        ${systemctl} stop lnd.service
      else
        echo "Failed to restart lnd after deleting macaroon root keys." \
          "The old lnd process has stopped or is stopping." >&2
      fi
      exit 1
    fi
  '';

  # Runs as the lnd user. Creates an lncli profile file without profiles if there
  # is none or it's empty, for example after a crash. lncli parses the file also
  # with an empty --profile, and an empty file makes it fail. Leave a non-empty
  # file alone: the lnd user owns it.
  createProfileFile = nbLib.script "lncli-create-profile-file" ''
    dir=${escapeShellArg lncliDir}
    umask 077
    [[ -s $dir/profiles.json ]] || { mkdir -p "$dir" && echo "{}" > "$dir/profiles.json"; }
  '';

  # Runs as the lnd user and decodes the macaroon on stdin. lncli takes the
  # macaroon only in argv, which every local user can read, or from a file.
  # A pipe belongs to its creator, so lncli as lnd can't open a pipe from root
  # as /dev/stdin. `cat` passes the macaroon on through a pipe of the lnd user.
  printMacaroon = nbLib.script "lnd-print-macaroon" ''
    ${pkgs.coreutils}/bin/cat | ${cfg.package}/bin/lncli printmacaroon --macaroon_file /dev/stdin
  '';

  # Only root may write this dir. The services read their macaroons there as
  # their own users and follow symlinks. If lnd could replace a macaroon with a
  # symlink, a service would send lnd another of its files as the macaroon.
  macaroonDir = "/run/lnd";

  # Usage: lnd-clean-macaroon-dir <macaroon dir>
  # Before root owned the macaroon dir, lnd could plant entries there, like a
  # symlink at a macaroon name, or a dir, which makes `mv` fail. Remove all
  # entries that aren't regular files, symlinks first, so that a large planted
  # dir can't delay them. This runs first, before lnd's preStart, which runs as
  # lnd and could fail, and before lnd, which could delay its ready signal and
  # so `ExecStartPost`. Only root can write the dir, so lnd can't plant entries
  # again.
  cleanMacaroonDir = nbLib.rootScript "lnd-clean-macaroon-dir" ''
    dir=''${1:?}
    find "$dir" -mindepth 1 -maxdepth 1 -type l -delete
    find "$dir" -mindepth 1 -maxdepth 1 ! -type f -exec rm -rf -- {} +
  '';

  # Usage: lnd-create-macaroons <macaroon dir>
  # This script runs as root, because setting the macaroon owners needs root.
  # The lnd data dir is writable by the lnd user, which could place symlinks
  # there. So never read or write files as root via paths in this dir:
  # - Run lncli as the lnd user. It reads the admin macaroon itself and gets
  #   the baked macaroons on stdin.
  #   Its output is controlled by lnd: limit its size and validate it.
  # - Create the macaroons in a root-only dir and move them to the macaroon
  #   dir via rename (`mv -T`), which doesn't follow symlinks.
  #   Renaming requires both dirs to be on the same filesystem (`/run`).
  createMacaroons = nbLib.rootScript "lnd-create-macaroons" ''
    macaroonDir=''${1:?}
    tmpDir=$(mktemp -d /run/lnd-macaroons.XXXXXX)
    trap 'rm -rf "$tmpDir"' EXIT
    # Only the macaroon's user may read it. The file's group is the user's
    # primary group, which may be shared. Normal users get `users` by default.
    umask u=r,go=

    # lncli prefers a default profile in ~/.lncli over its flags, and the lnd
    # user owns its home. An empty --profile turns profiles off, but lncli
    # accepts it only when the profile file exists. If lnd deletes the file
    # in between, lncli fails.
    ${runuser} -u ${cfg.user} -- ${createProfileFile}
    lncli() {
      ${lncliAsLnd} --macaroonpath '${cfg.networkDir}/admin.macaroon' "$@"
    }
    # A larger size limit, so that many root keys don't block the start
    staleIds() {
      lncli listmacaroonids | head -c 1048576 |
        ${jq} -nr -f ${./lnd-macaroons/stale-ids.jq} \
          --arg first ${macaroonIdRange.first} --arg last ${macaroonIdRange.last} \
          --argjson current ${escapeShellArg (builtins.toJSON rootKeyIds)}
    }

    # Revoke all copies of macaroons that are no longer configured
    stale=$(staleIds)
    if [[ $stale ]]; then
      for id in $stale; do
        echo "Delete the root key of stale macaroon ID $id"
        lncli deletemacaroonid "$id" | head -c 65536 |
          ${jq} -se -f ${./lnd-macaroons/deleted.jq} >/dev/null
      done
      remaining=$(staleIds)
      if [[ $remaining ]]; then
        echo "lnd didn't delete the root keys of stale macaroon IDs:" "$remaining" >&2
        exit 1
      fi
    fi

    # Usage: bake <name> <user> <root key ID> <entity:action>...
    bake() {
      local name=$1 user=$2 id=$3 hex
      shift 3
      local tmpMacaroon="$tmpDir/$name.macaroon"
      echo "Create custom macaroon $name with root key ID $id"
      hex=$(lncli bakemacaroon --root_key_id "$id" "$@" | head -c 65536)
      if [[ ! $hex =~ ^[0-9a-f]+$ ]]; then
        echo "lncli didn't print a macaroon for $name" >&2
        exit 1
      fi
      printf '%s' "$hex" | ${pkgs.xxd}/bin/xxd -p -r > "$tmpMacaroon"
      # Check what lnd baked. printmacaroon decodes the macaroon locally and
      # doesn't print it.
      if ! ${runuser} -u ${cfg.user} -- ${printMacaroon} < "$tmpMacaroon" | head -c 65536 |
        ${jq} -e --arg id "$id" \
          '.root_key_id == $id and (.permissions | unique) == ($ARGS.positional | unique)' \
          --args "$@" >/dev/null
      then
        echo "Macaroon $name doesn't have root key ID $id and the configured permissions" >&2
        exit 1
      fi
      chown "$user": "$tmpMacaroon"
      mv -fT "$tmpMacaroon" "$macaroonDir/$name.macaroon"
    }
    ${optionalString hasOptionalPermissions keepRegistered
      + concatStrings (mapAttrsToList bakeMacaroon cfg.macaroons)}
    # Deleting a root key doesn't close the streams that were opened with it.
    # Restart lnd once to close them. The next start finds no stale IDs.
    # Restart after this start has finished, as a restart during it would kill
    # this script and fail the start.
    if [[ $stale ]]; then
      echo "Restart lnd to close the connections of deleted macaroons"
      ${config.systemd.package}/bin/systemd-run --no-block --quiet --collect \
        --description="Restart lnd after deleting macaroon root keys" \
        --property=After=lnd.service ${restartLnd}
    fi
  '';
in {
  inherit options;

  config = mkIf cfg.enable {
    assertions = [
      { assertion = allUnique rootKeyIds;
        message = "Two macaroons in services.lnd.macaroons have the same root key ID. Rename one of them.";
      }
    ] ++ concatLists (mapAttrsToList (name: macaroon: [
      { # The name is part of file names: `<name>.macaroon` must fit 255 bytes
        assertion = builtins.match "[A-Za-z0-9_-][A-Za-z0-9._-]*" name != null
          && stringLength name <= 246;
        message = ''
          The name of services.lnd.macaroons.${name} may only contain letters, digits,
          `.`, `_` and `-`, must not start with `.` and may have at most 246 characters.
        '';
      }
      { assertion = !elem (canonicalPermissions macaroon.permissions) [ null [] ];
        message = ''
          services.lnd.macaroons.${name}.permissions must be a non-empty, comma-separated
          list of objects like {"entity":"info","action":"read"}, with exactly these two
          fields, both strings without a colon.
        '';
      }
      { assertion = let optionalOnes = canonicalPermissions macaroon.optionalPermissions; in
          optionalOnes != null && all (p: p.entity == "uri" && p.action != "") optionalOnes;
        message = ''
          services.lnd.macaroons.${name}.optionalPermissions must be a comma-separated
          list of `uri` permissions like {"entity":"uri","action":"/walletrpc.WalletKit/ListUnspent"},
          with exactly these two fields, both strings without a colon, and a non-empty
          action. Put other permissions in `permissions`.
        '';
      }
    ]) cfg.macaroons);

    # Not lnd's `RuntimeDirectory`, which the lnd user would own. The dir stays
    # while lnd restarts, as services may read the macaroons then.
    systemd.tmpfiles.rules = [ "d ${macaroonDir} 0711 root root - -" ];

    systemd.services.lnd.serviceConfig = {
      ExecStartPre = mkBefore [ "${cleanMacaroonDir} ${macaroonDir}" ];
      ExecStartPost = [ "${createMacaroons} ${macaroonDir}" ];
    };
  };
}
