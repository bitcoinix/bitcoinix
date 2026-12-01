{ config, lib, pkgs, utils, ... }:

with lib;
let
  options = {
    services.lnd.lndconnect = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Add a `lndconnect` binary to the system environment which prints
          connection info for lnd clients.
          See: https://github.com/LN-Zap/lndconnect

          Usage:
          ```bash
            # Print QR code
            lndconnect

            # Print URL
            lndconnect --url
          ```

          This does not change the listen address of the lnd REST server
          (`services.lnd.restAddress`), which is localhost by default.
          To connect a client, enable `services.lnd.lndconnect.onion`, use
          the WireGuard preset, or set `services.lnd.restAddress` yourself.
        '';
      };
      onion = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Create an onion service for the lnd REST server,
          which is used by lndconnect.
          The onion service forwards to the Unix socket `/run/lnd-rest/rest.sock`,
          where lnd also serves REST. lnd keeps listening on
          `services.lnd.restAddress`.
        '';
      };
    };

    services.clightning.plugins.clnrest.lnconnect = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Add a `lnconnect-clnrest` binary to the system environment which prints
          connection info for Core Lightning clients.
          See: https://github.com/LN-Zap/lndconnect

          Usage:
          ```bash
            # Print QR code
            lnconnect-clnrest

            # Print URL
            lnconnect-clnrest --url
          ```

          This does not change the listen address of the clnrest server
          (`services.clightning.plugins.clnrest.address`), which is localhost by default.
          To connect a client, enable
          `services.clightning.plugins.clnrest.lnconnect.onion`, use the
          WireGuard preset, or set the address yourself.
        '';
      };
      onion = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Create an onion service for the clnrest server,
          which is used by lnconnect.
        '';
      };
    };

    nix-bitcoin.mkLndconnect = mkOption {
      readOnly = true;
      default = mkLndconnect;
      description = ''
        A function to create a lndconnect binary.
        See the source for further details.
      '';
    };
  };

  nbLib = config.nix-bitcoin.lib;
  runAsUser = config.nix-bitcoin.runAsUserCmd;

  inherit (config.services)
    lnd
    clightning;

  inherit (clightning.plugins) clnrest;

  # The `lnd-rest` onion service forwards to this socket of lnd
  lndRestSocketDir = "/run/lnd-rest";
  lndRestSocket = "${lndRestSocketDir}/rest.sock";
  # Mounts the dir on itself with `nosymfollow`
  lndRestMount = "${utils.escapeSystemdPath lndRestSocketDir}.mount";

  mkLndconnect = {
    name,
    shebang ? "#!${pkgs.stdenv.shell} -e",
    isClnrest ? false,
    port,
    authSecretPath,
    enableOnion,
    onionService ? null,
    # Instead of `onionService`: the name of an onion address file in the dir of
    # the user that runs the script, see ./onion-addresses.nix
    userOnionService ? null,
    certPath ? null,
    # Instead of `certPath`: Bash code that prints the cert path.
    # It runs only when the URL includes the cert and the args don't set
    # `--tlscertpath`.
    getCertPathCmd ? null,
    # The user that owns `authSecretPath` and the cert of `getCertPathCmd`.
    # It can replace them with links to files that the caller can read. So when
    # this is set, the script reads only regular files of this user and passes
    # their content to lndconnect through file descriptors.
    secretsOwner ? null
  }:
  let
    useCertPathCmd = getCertPathCmd != null && !enableOnion;
    checkOwner = secretsOwner != null;
    onionDir = config.nix-bitcoin.onionAddresses.dataDir;
    onionFile = if userOnionService != null
      then ''"${onionDir}/$(id -un)/${userOnionService}"''
      else "'${onionDir}/${onionService}'";
    certArg =
      if enableOnion then "--nocert"
      # Empty when the args include `--nocert` or `--tlscertpath`
      else if useCertPathCmd then ''''${certPath:+--tlscertpath="$certPath"}''
      else if certPath != null then "--tlscertpath='${certPath}'"
      else "--nocert";
  in
  # TODO-EXTERNAL:
  # lndconnect requires a --configfile argument, although it's unused
  # https://github.com/LN-Zap/lndconnect/issues/25
  lib.hiPrio (pkgs.writeScriptBin name ''
    ${shebang}
    ${optionalString enableOnion ''
      # Never run lndconnect without a host. It then asks public services for
      # the node's IP over clearnet and prints a URL with that IP.
      # lndconnect uses the last `--host`, so a host in the args replaces the
      # onion address.
      host=
      prevArg=
      for arg; do
        # Like lndconnect, take no args after `--` as options
        if [[ $arg == -- ]]; then
          break
        fi
        if [[ $prevArg == --host || $arg == --host=* ]]; then
          host=''${arg#--host=}
          # lndconnect removes the double quotes around a value, so `""` is empty too
          if [[ ! $host || $host == '""' ]]; then
            echo "Error: --host needs a value" >&2
            exit 1
          fi
        fi
        prevArg=$arg
      done
      if [[ ! $host ]]; then
        onionFile=${onionFile}
        if ! host=$(cat "$onionFile") || [[ ! $host =~ ^[a-z2-7]{56}\.onion$ ]]; then
          {
            echo "Error: Can't read an onion address from $onionFile"
            echo "Tor or the onion-addresses service may not have started yet. Check them with"
            echo "'systemctl status tor onion-addresses'."
            echo "Or user $(id -un) has no access to this onion address. See option"
            echo "'nix-bitcoin.onionAddresses.access'."
          } >&2
          exit 1
        fi
      fi
    ''}
    ${optionalString checkOwner ''
      readOwned() {
        local content
        if [[ -f $1 ]] && content=$(
             { [[ -f /dev/stdin && $(stat -L -c %U /dev/stdin) == ${escapeShellArg secretsOwner} ]] &&
               head -c 65536; } < "$1"
           ); then
          printf '%s\n' "$content"
        else
          echo "Error: '$1' isn't a regular file of user ${secretsOwner}" >&2
          return 1
        fi
      }
      auth=$(readOwned '${authSecretPath}')
    ''}
    ${optionalString useCertPathCmd ''
      certPath=
      needsCertPath=1
      for arg; do
        case $arg in
          --nocert|--tlscertpath|--tlscertpath=*) needsCertPath= ;;
        esac
      done
      if [[ $needsCertPath ]]; then
        certPath=$(${getCertPathCmd}) || exit
        ${optionalString checkOwner ''
          cert=$(readOwned "$certPath")
          certPath=/dev/fd/4
        ''}
      fi
    ''}
    url=$(
      ${getExe config.nix-bitcoin.pkgs.lndconnect} --url \
        ${optionalString enableOnion ''--host="$host"''} \
        --port=${toString port} \
        ${certArg} \
        --adminmacaroonpath=${if checkOwner then "/dev/fd/3" else "'${authSecretPath}'"} \
        --configfile=/dev/null "$@" \
        ${optionalString checkOwner ''3<<< "$auth" 4<<< "''${cert-}"''}
    )

    ${optionalString isClnrest
      # Change URL protocol to clnrest and replace the macaroon with a rune.
      ''
        rune=${if checkOwner then "$auth" else "$(cat '${authSecretPath}')"}
        # Bash substitution keeps the rune out of process arguments, which
        # every local user can read through /proc/<pid>/cmdline.
        url=''${url/#lndconnect/clnrest}
        url=''${url/macaroon=*/rune=$rune}
      ''
     }

    # If --url is in args
    if [[ " $* " =~ " --url " ]]; then
      echo "$url"
    else
      # This UTF-8 encoding yields a smaller, more convenient output format
      # compared to the native lndconnect output
      echo -n "$url" | ${getExe pkgs.qrencode} -t UTF8 -o -
    fi
  '');

  # Like onion-services.nix, give the operator onion access only when the
  # operator role is enabled, so that access stays an explicit choice
  operator = config.nix-bitcoin.operator;
  operatorName = operator.name;
in {
  inherit options;

  config = mkMerge [
    (mkIf (lnd.enable && lnd.lndconnect.enable)
      (mkMerge [
        {
          environment.systemPackages = [(
            mkLndconnect {
              name = "lndconnect";
              # Run as lnd user because the macaroon and cert are not group-readable
              shebang = "#!/usr/bin/env -S ${runAsUser} ${lnd.user} ${pkgs.bash}/bin/bash";
              enableOnion = lnd.lndconnect.onion;
              onionService = "${lnd.user}/lnd-rest";
              port = lnd.restPort;
              inherit (lnd) certPath;
              authSecretPath = "${lnd.networkDir}/admin.macaroon";
            }
          )];

          # Don't change `lnd.restAddress`. Exposing the REST API must be an explicit choice.
        }

        (mkIf lnd.lndconnect.onion {
          services.tor = {
            enable = true;
            relay.onionServices.lnd-rest = nbLib.mkOnionService {
              target.unix = lndRestSocket;
              port = lnd.restPort;
            };
          };
          # Tor runs in a root dir of its own. The bind mount needs the dir when
          # tor starts. tmpfiles creates it before, at boot and on a switch, and
          # the dir stays while lnd restarts. connect() works on a read-only mount.
          systemd.services.tor.serviceConfig.BindReadOnlyPaths = [ lndRestSocketDir ];
          # Only lnd can create entries, and only lnd and tor can enter.
          # setgid gives the socket the tor group.
          systemd.tmpfiles.rules = [ "d '${lndRestSocketDir}' 2750 ${lnd.user} tor - -" ];
          # Tor must only reach lnd's socket. lnd can create symlinks in the dir,
          # so mount the dir on itself with `nosymfollow`. Then tor's connect()
          # fails on a symlink there. lnd and tor still share the dir and its
          # socket. Tor's bind mount of the dir copies the `nosymfollow` flag,
          # so tor must start after this mount. If the mount fails, tor doesn't
          # start.
          systemd.mounts = [{
            what = lndRestSocketDir;
            where = lndRestSocketDir;
            options = "bind,nosymfollow";
            unitConfig = {
              # The default `Before=local-fs.target` would form a cycle with the order
              # after tmpfiles, which creates the dir at boot
              DefaultDependencies = false;
              # systemd would create a missing dir as root:root 0755. Then tor would
              # start, but lnd couldn't create its socket. The failed assertion fails
              # the start before systemd creates the dir, and tor fails with it.
              AssertPathIsDirectory = lndRestSocketDir;
            };
            after = [ "systemd-tmpfiles-setup.service" ];
            before = [ "umount.target" ];
            conflicts = [ "umount.target" ];
          }];
          systemd.services.tor.unitConfig.RequiresMountsFor = [ lndRestSocketDir ];

          services.lnd.restSocket = lndRestSocket;
          systemd.services.lnd = {
            # lnd's mount namespace gets a copy of the mount when lnd starts after
            # it, and lnd's socket keeps this copy busy. The mount can't stop while
            # lnd runs. So lnd stops or restarts with the mount, also when only the
            # mount stops or restarts, e.g. on a switch that changes the mount unit,
            # and lnd stops first. lnd doesn't need the mount, so it doesn't
            # require it.
            partOf = [ lndRestMount ];
            after = [ lndRestMount ];
            # Right before lnd starts. lnd can't listen on a socket that a crash
            # left behind.
            preStart = mkAfter "rm -f '${lndRestSocket}'";
            serviceConfig = {
              ReadWritePaths = [ lndRestSocketDir ];
              # lnd creates the socket with its umask 0022, but tor needs write
              # access to connect. lnd is ready only after its REST listeners are
              # up. `-`: with REST turned off in `services.lnd.extraConfig`,
              # there's no socket, and lnd still starts.
              ExecStartPost = mkBefore [ "-${pkgs.coreutils}/bin/chmod 660 ${lndRestSocket}" ];
            };
          };
          # Two definitions, so that `operatorName == lnd.user` is not a duplicate key
          nix-bitcoin.onionAddresses.access = mkMerge [
            { ${lnd.user} = [ "lnd-rest" ]; }
            (mkIf operator.enable { ${operatorName} = [ "lnd-rest" ]; })
          ];
        })
      ]))

    (mkIf (clnrest.enable && clnrest.lnconnect.enable)
      (mkMerge [
        {
          environment.systemPackages = [(
            mkLndconnect {
              name = "lnconnect-clnrest";
              # Root runs it as the clightning user, which owns the admin rune and
              # clnrest's cert, like lndconnect runs as the lnd user
              shebang = "#!/usr/bin/env -S ${nbLib.runAsUserIfRoot clightning.user} ${pkgs.stdenv.shell} -e";
              isClnrest = true;
              secretsOwner = clightning.user;
              enableOnion = clnrest.lnconnect.onion;
              userOnionService = "clnrest";
              inherit (clnrest) port;
              # Ask clightning for clnrest's cert dir, which `clnrest-certs` can change.
              # The query fails when clightning is down, or when the caller can't read
              # a config file that lightning-cli reads, for example an include file.
              # Then use the default dir, as before.
              getCertPathCmd = let
                defaultCert = "${clightning.networkDir}/server.pem";
              in ''
                if ! response=$(${clightning.cli}/bin/lightning-cli listconfigs clnrest-certs) ||
                   ! ${clnrest.serverCertPathFromConfigs} <<< "$response"; then
                  {
                    echo "Warning: Can't ask clightning for clnrest's cert dir''${response:+: $response}"
                    echo "Warning: The URL has the cert from the default dir: ${defaultCert}"
                    echo "Warning: With clnrest-certs set, run this while clightning runs or pass --tlscertpath."
                  } >&2
                  echo '${defaultCert}'
                fi
              '';
              authSecretPath = "${clightning.networkDir}/admin-rune";
            }
          )];

          # Don't change `clnrest.address`. Exposing the REST API must be an explicit choice.
        }

        (mkIf clnrest.lnconnect.onion {
          services.tor = {
            enable = true;
            relay.onionServices.clnrest = nbLib.mkOnionService {
              target.addr = nbLib.connectAddress clnrest.address;
              target.port = clnrest.port;
              inherit (clnrest) port;
            };
          };
          # The operator's copy also allows nodeinfo to show the clnrest onion address.
          # Two definitions, so that `operatorName == clightning.user` is not a duplicate key
          nix-bitcoin.onionAddresses.access = mkMerge [
            # Without clightning, its user doesn't exist
            (mkIf clightning.enable { ${clightning.user} = [ "clnrest" ]; })
            (mkIf operator.enable { ${operatorName} = [ "clnrest" ]; })
          ];
        })
      ])
    )
  ];
}
