{ config, lib, pkgs, ... }:

with lib;
let
  options = {
    services.clightning.plugins.clnrest = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Enable clnrest (Core Lightning plugin).

          clnrest provides a Core Lightning REST API, using Core Lightning RPC calls as its backend.
          It also broadcasts Core Lightning notifications to listeners connected to its websocket server.

          See here for all available options:
          https://docs.corelightning.org/docs/rest
          Extra options can be set via `services.clightning.extraConfig`.
        '';
      };
      address = mkOption {
        # clnrest listens on the first address that a host name resolves to, like
        # ::1 for localhost. Tor resolves its onion service's target to 127.0.0.1.
        # The type error is the only message that an affected operator is sure to
        # see. NixOS's warnings or RTL's assertions can read this address before
        # a versioning notice prints.
        type = with nbLib.types; withNote
          "with an onion service, a host name may have leaked clnrest's admin rune, see the 0.2.2 upgrade notes"
          ipAddress;
        default = "127.0.0.1";
        description = "Address to listen for REST connections.";
      };
      port = mkOption {
        type = nbLib.types.nonZeroPort;
        default = 3010;
        description = "REST server port.";
      };
      createAdminRune = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Create a rune with admin permissions at path `''${config.services.clightning.networkDir}/admin-rune`.
        '';
      };
      package = mkOption {
        type = types.package;
        default = config.nix-bitcoin.pkgs.clightning-plugins.clnrest;
        defaultText = "config.nix-bitcoin.pkgs.clightning-plugins.clnrest";
        description = "The package providing clnrest binaries.";
      };
      # Used by `../rtl.nix` and `../lndconnect.nix`
      serverCertPathFromConfigs = mkOption {
        internal = true;
        readOnly = true;
        default = nbLib.script "clnrest-server-cert-path" ''
          certsDir=$(${pkgs.jq}/bin/jq -er '.configs["clnrest-certs"].value_str // ""')
          # Without `clnrest-certs`, the dir is clnrest's working dir, the network
          # dir, which is also where a relative dir starts.
          case $certsDir in
            "") certsDir='${clightning.networkDir}' ;;
            /*) ;;
            *) certsDir='${clightning.networkDir}'/$certsDir ;;
          esac
          printf '%s\n' "$certsDir/server.pem"
        '';
        defaultText = "(See source)";
        description = ''
          A script that reads the output of `lightning-cli listconfigs clnrest-certs`
          from stdin and prints the path of clnrest's server certificate.
          The callers ask clightning instead of reading `extraConfig`, because
          `clnrest-certs` can also be set in an included or per-network config file.
        '';
      };
      # Used by `../rtl.nix` and `../btcpayserver.nix`
      runeScript = mkOption {
        internal = true;
        readOnly = true;
        default = runeScript;
        defaultText = "(See source)";
        description = ''
          A function that returns a root script for `ExecStartPre` of a service
          that connects to clnrest. The script gives the service a rune that allows
          only the given methods, and a copy of clnrest's server certificate.
        '';
      };
    };

    # Internal read-only options used by `./nodeinfo.nix` and `./onion-services.nix`
    services.clnrest = let
      inherit (config.nix-bitcoin.lib) mkAlias;
    in {
      enable = mkAlias cfg.enable;
      address = mkAlias cfg.address;
      port = mkAlias cfg.port;
    };
  };

  cfg = config.services.clightning.plugins.clnrest;
  nbLib = config.nix-bitcoin.lib;
  inherit (config.services) clightning;

  runePath = "${clightning.networkDir}/admin-rune";

  # clightning gives a new rune the next unique ID, also when this ID is
  # blacklisted. So a service's start creates up to this many runes in a row.
  maxRuneAttempts = 10;
  # Reads the output of `showrunes`, which lists the runes that clightning stored.
  # Prints "keep" while the service's stored rune has the service's restrictions
  # and isn't blacklisted, else "create". Then it prints the unique IDs of all
  # other runes with the service's marker that aren't blacklisted, one per line.
  # These are the service's earlier runes, for example ones with other
  # restrictions or ones that a lost stored rune left behind. Blacklisting an ID
  # revokes every rune with this ID.
  # clightning gives each new rune its own ID, but it counts them in its database.
  # So after a start on a new database, a new rune can get the ID of an older rune
  # that clightning doesn't list, see `docs/service/rtl.md`.
  runeAction = pkgs.writeText "clnrest-rune-action.jq" ''
    def restrictions: [.restrictions[] | [.alternatives[] | .fieldname + .condition + .value]];
    [.runes[] | select(.blacklisted | not)] as $valid
    | (first($valid[] | select(.rune == $rune and restrictions == $want)) // null) as $kept
    | (if $kept then "keep" else "create" end),
      ($valid[] | select((restrictions | any(. == [$marker])) and .unique_id != $kept.unique_id)
       | .unique_id)
  '';

  # A root script for `ExecStartPre` of a service that connects to clnrest.
  # It gives the service a rune that allows only `methods`, and copies clnrest's
  # server cert for the service to pin.
  # - name: names the script, the rune's marker and the stored rune
  # - label: names the service in messages
  # - user, group: own the copies
  # - runeDest: the copy of the rune, as printf writes it with `runeFormat`
  # - certDest: the copy of clnrest's server cert
  runeScript = { name, label, user, group, methods, runeDest, runeFormat ? "%s\\n", certDest }: let
    # A comment restriction, which clightning ignores when it checks the rune.
    # It marks the runes that this script creates.
    marker = "bitcoinix-${name}#";
    restrictions = builtins.toJSON [
      (map (method: "method=${method}") methods)
      [ marker ]
    ];
    # In clightning's network dir, which the service can't write. Services had
    # more access before, like RTL the admin rune and BTCPay Server the RPC
    # socket, so a file that the service can change must not decide which rune
    # is revoked.
    storedRune = "${clightning.networkDir}/${name}-rune";
  in nbLib.rootScript "${name}-create-clnrest-rune-file" ''
    ${nbLib.installAsUser user group}
    # Leaves time for the service's startup within systemd's 90 s
    ${nbLib.runAsBounded { seconds = 60; task = "preparing ${label}'s clnrest credentials"; }}
    asClightning() {
      runAs ${clightning.user} "$@"
    }
    cli() {
      asClightning ${clightning.cli}/bin/lightning-cli "$@"
    }
    jq=${pkgs.jq}/bin/jq
    restrictions=${escapeShellArg restrictions}

    # Create the service's rune once and keep it, see `runeAction`.
    # Pass the rune to jq in a file: arguments are visible to all local users.
    # lightning-cli can succeed without an answer, which must not count as "create".
    checkRune() {
      local actions
      if ! actions=$(cli showrunes | $jq -r --rawfile rune <(printf '%s' "$rune") \
                       --argjson want "$restrictions" --arg marker ${escapeShellArg marker} \
                       -f ${runeAction}) ||
         [[ ''${actions%%$'\n'*} != @(keep|create) ]]; then
        echo "Error: Can't check ${label}'s rune" >&2
        exit 1
      fi
      { read -r action; mapfile -t earlierRunes; } <<< "$actions"
    }
    # Only an absent directory entry means no rune. A failed lookup or read
    # must stop the script before checkRune can schedule a valid rune for revocation.
    # The trailing /. also searches the directory when its name is a symlink.
    kind=$(asClightning ${pkgs.findutils}/bin/find '${clightning.networkDir}/.' \
      -maxdepth 1 -name '${name}-rune' -printf %y)
    rune=
    if [[ $kind ]]; then
      if [[ $kind != f ]]; then
        echo "Error: '${storedRune}' is not a regular file." >&2
        exit 1
      fi
      rune=$(asClightning head -c 65536 '${storedRune}')
    fi
    checkRune
    # Revoke the service's earlier runes before it creates a new one, so that a
    # failed start revokes them too
    for id in "''${earlierRunes[@]}"; do
      echo "Revoke ${label}'s earlier rune with unique ID $id"
      if ! response=$(cli blacklistrune "$id" "$id"); then
        echo "Error: Can't revoke ${label}'s rune with unique ID $id: $response" >&2
        exit 1
      fi
    done
    if [[ $action != keep ]]; then
      if [[ $rune ]]; then
        echo "'${storedRune}' holds no stored rune with ${label}'s restrictions. Create a new one."
      fi
      # Check each new rune too, see `maxRuneAttempts`
      for (( attempt = 1; ; attempt++ )); do
        if ! response=$(cli createrune restrictions="$restrictions") ||
           ! rune=$($jq -er .rune <<< "$response") || [[ ! $rune ]]; then
          echo "Error: Can't create ${label}'s rune: $response" >&2
          exit 1
        fi
        checkRune
        if [[ $action == keep ]]; then
          break
        fi
        id=$($jq -r .unique_id <<< "$response")
        if (( attempt == ${toString maxRuneAttempts} )); then
          echo "Error: The unique IDs of ${label}'s last $attempt new runes, up to $id, are" \
               "blacklisted. ${label}'s next start tries the next IDs." >&2
          exit 1
        fi
        echo "${label}'s new rune has the blacklisted unique ID $id. Create another one."
      done
      # Replace the file in one step, so that a crash can't leave a partial rune
      tmp=$(asClightning mktemp '${storedRune}.XXXXXX')
      asClightning tee "$tmp" <<< "$rune" > /dev/null
      asClightning mv -fT "$tmp" '${storedRune}'
    fi
    printf ${escapeShellArg runeFormat} "$rune" > "$tmpFile"
    installAsUser '${runeDest}'

    # Copy clnrest's cert. Ask clightning for clnrest's cert dir, which
    # `clnrest-certs` can change.
    # The query fails when clnrest isn't running, for example because
    # another process took its port. The service's next start tries again.
    if ! response=$(cli listconfigs clnrest-certs) ||
       ! cert=$(${cfg.serverCertPathFromConfigs} <<< "$response"); then
      echo "Error: Can't get clnrest's cert dir from clightning: $response" >&2
      exit 1
    fi
    # clnrest creates the cert before it listens, which clightning's start
    # waits for. When it's still missing, the service's next start tries again.
    asClightning head -c 65536 "$cert" > "$tmpFile"
    if [[ ! -s $tmpFile ]]; then
      echo "Error: '$cert' is empty" >&2
      exit 1
    fi
    installAsUser '${certDest}'
  '';
in
{
  inherit options;

  config = mkIf cfg.enable {
    # clnrest joins its host and port as `host:port`
    services.clightning.pluginsConfig = ''
      plugin=${lib.getExe cfg.package}
      clnrest-host=${nbLib.bracketIPv6 cfg.address}
      clnrest-port=${toString cfg.port}
    '';

    systemd.services.clightning.postStart = mkAfter (
      optionalString cfg.createAdminRune ''
        runeFile='${runePath}'
        # Earlier versions installed an empty or `null` rune when `createrune`
        # failed. Replace such a file like a missing one, but keep any other file.
        if [[ ! -e $runeFile ]] ||
           [[ -f $runeFile && -r $runeFile && $(< "$runeFile") =~ ^(null)?$ ]]; then
          # Fail the start instead of installing a bad rune.
          # `Restart=on-failure` then tries again.
          if ! response=$(${clightning.cli}/bin/lightning-cli createrune) ||
             ! rune=$(${pkgs.jq}/bin/jq -er .rune <<< "$response") || [[ ! $rune ]]; then
            echo "Error: Can't create the admin rune: $response" >&2
            exit 1
          fi
          # Replace the file in one step, so that a crash can't leave a partial rune
          install -T -m 640 <(echo "$rune") "$runeFile.tmp"
          mv -fT "$runeFile.tmp" "$runeFile"
        fi
      '' +
      # Wait until the clnrest server is listening.
      # Usually, the server is already listening at this point.
      # But when clnrest is running for the first time, certificates are generated
      # before the server starts, which can take a few seconds.
      ''
        while ! { exec 3>/dev/tcp/${nbLib.address cfg.address}/${toString cfg.port}; } &>/dev/null; do
          sleep 0.1
        done
      ''
    );
  };
}
