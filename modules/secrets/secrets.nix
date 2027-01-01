# `args.options`, because the let below binds `options`
args@{ config, pkgs, lib, ... }:

with lib;
let
  options.nix-bitcoin = {
    secretsDir = mkOption {
      # A path value fails an assertion below. Until then, `toString` keeps modules
      # from copying the dir to the world-readable store when they interpolate it.
      type = types.coercedTo types.path toString types.str;
      default = "/etc/nix-bitcoin-secrets";
      description = ''
        Directory to store secrets, as a plain string outside the Nix store.
        It must be an absolute path of only the characters A-Z, a-z, 0-9, `.`, `_`,
        `/`, `+` and `-`, without `.` or `..` parts, `//` or a trailing `/`.
        Modules use it unquoted in shell scripts and systemd settings, where a space
        or `%` would change the path.
      '';
    };

    setupSecrets = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Set permissions for existing secrets in {option}`nix-bitcoin.secretsDir`
        before services are started.

        The directory is accessible only to root while permissions are set. A
        failed run leaves it that way until setup succeeds, so services cannot
        read any of its secrets. Declared secrets must be writable inside the
        setup-secrets sandbox; symlinks to files outside the secrets directory
        can cause setup to fail.
      '';
    };

    generateSecrets = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Automatically generate all required secrets before services are started.
        Note: Make sure to create a backup of the generated secrets.
      '';
    };

    generateSecretsCmds = mkOption {
      type = types.attrsOf types.lines;
      default = {};
      description = ''
        Bash expressions for generating secrets, run in
        {option}`nix-bitcoin.secretsDir` by the sandboxed setup-secrets service.
        Commands have no IP network access and can write only to the secrets
        directory and private temporary directories. Temporary files are not
        shared with other services. Commands requiring writable executable
        memory (such as JIT compilation) or setuid/setgid file modes are blocked.

        To generate all secrets separately, supply them before setup-secrets
        starts and disable {option}`nix-bitcoin.generateSecrets`.
      '';
    };

    # Currently, this is used only by ../deployment/nixops.nix
    deployment.secretsDir = mkOption {
      # `toString` keeps a path value from being copied into the store when
      # nixops.nix interpolates it. An assertion in ../deployment/nixops.nix
      # refuses a dir that's in the store.
      type = types.coercedTo types.path toString types.path;
      description = ''
        Directory of local secrets on the machine that deploys, as a plain string
        outside the Nix store. NixOps reads the secret files from it and transfers
        them to the bitcoinix node. A Nix path value outside the store becomes a
        plain string, so Nix doesn't copy the dir into the store. A dir in the
        store, like an interpolated path or a path inside a flake, fails an assertion.
      '';
    };

    secrets = mkOption {
      default = {};
      description = ''
        Secret files in {option}`nix-bitcoin.secretsDir` that the enabled
        services use, keyed by file name, with the owner and permissions each
        file needs. The services declare their own secrets here.

        With {option}`nix-bitcoin.setupSecrets`, `setup-secrets` applies these
        owners and permissions before the services start. With
        `nix-bitcoin.secretsSetupMethod = "manual"`, set them yourself.
      '';
      type = with types; attrsOf (submodule (
        { config, ... }: {
          options = {
            user = mkOption {
              type = str;
              default = "root";
              description = "User that owns the secret file.";
            };
            group = mkOption {
              type = str;
              default = config.user;
              defaultText = literalExpression "user";
              description = "Group of the secret file.";
            };
            permissions = mkOption {
              type = str;
              default = "440";
              description = ''
                Mode of the secret file, in the octal notation of
                {command}`chmod`.
              '';
            };
            allowEmpty = mkOption {
              type = bool;
              default = false;
              description = ''
                Whether `setup-secrets` accepts an empty file for this secret.
                Otherwise, an empty file fails setup like a missing one.
              '';
            };
          };
        }
      ));
    };

    secretsSetupMethod = mkOption {
      type = with types; nullOr str;
      default = null;
      description = ''
        How the secrets in {option}`nix-bitcoin.secretsDir` are provided.
        Evaluation fails while this is `null`. Values:

        - `"setup-secrets"`: set automatically when
          {option}`nix-bitcoin.setupSecrets` or
          {option}`nix-bitcoin.generateSecrets` is enabled.
        - `"nixops"`: set by the NixOps deployment module.
        - `"manual"`: you provide the secrets and set the owners and
          permissions declared in {option}`nix-bitcoin.secrets` yourself,
          before the services start.

        For any value other than `"manual"`, `nix-bitcoin-secrets.target` is
        started on every activation, and services start after it. A custom
        deployment method can set its own value and order its secrets setup
        before this target.
      '';
    };

    generateSecretsScript = mkOption {
      internal = true;
      default = let
        rpcauthSrc = pkgs.fetchurl {
          url = "https://raw.githubusercontent.com/bitcoin/bitcoin/d6cde007db9d3e6ee93bd98a9bbfdce9bfa9b15b/share/rpcauth/rpcauth.py";
          sha256 = "189mpplam6yzizssrgiyv70c9899ggh8cac76j4n7v0xqzfip07n";
        };
        # Usage: rpcauth <password-file>
        # Prints `<salt>$<hmac>`, the part after `rpcauth=<user>:` in bitcoin.conf.
        # rpcauth.py only accepts the password as an argv element, which any local
        # user can read via /proc/<pid>/cmdline. So reuse its salt and HMAC
        # functions and read the password from the file instead.
        # Clients read the password with `$(cat file)`, so match that: keep CR
        # bytes (`newline=""`) and strip trailing newlines only.
        rpcauth = pkgs.writers.writeBash "rpcauth" ''
          exec ${pkgs.python3}/bin/python -c '
          import runpy, sys
          rpcauth = runpy.run_path(sys.argv[1])
          with open(sys.argv[2], newline="") as f:
              password = f.read().rstrip("\n")
          if not password:
              sys.exit(f"rpcauth: {sys.argv[2]} contains no password")
          salt = rpcauth["generate_salt"](16)
          print(salt + "$" + rpcauth["password_to_hmac"](salt, password))
          ' ${rpcauthSrc} "$1"
        '';
      # Writes secrets to PWD
      in pkgs.writers.writeBash "generate-secrets" ''
        set -euo pipefail

        export PATH=${lib.makeBinPath (with pkgs; [ coreutils gnugrep ])}

        # Writes the output of a command to a temp file first, so that a failed
        # run leaves no empty or partial secret file behind.
        writeSecret() {
          local out=$1 tmp
          shift
          tmp=$(mktemp -- "$out.XXXXXX")
          if ! "$@" > "$tmp"; then
            rm -f -- "$tmp"
            exit 1
          fi
          syncedRename "$tmp" "$out"
        }
        # Moves a complete temp file into place, so that it survives a crash
        syncedRename() {
          sync -- "$1"
          # -T: fail instead of moving the file into a directory at "$2"
          mv -fT -- "$1" "$2"
          sync -- "$(dirname -- "$2")"
        }
        # Identity keys are created only when their path is absent. A new key
        # breaks everything that trusts the old one, so an empty key, or a
        # symlink to a missing file, fails instead.
        isAbsent() {
          [[ ! -e $1 && ! -L $1 ]]
        }
        checkKey() {
          if [[ ! -s $1 ]]; then
            echo "Error: Key file '$1' is empty or a symlink to a missing file." \
                 "Restore it from a backup, or delete it to generate a new key." \
                 "A new key breaks $2." >&2
            exit 1
          fi
        }
        makePasswordSecret() {
          # Passwords have alphabet {a-z, A-Z, 0-9} and ~119 bits of entropy.
          # Also regenerate an empty file, left by a failed run of an earlier version.
          [[ -s $1 ]] || writeSecret "$1" ${pkgs.pwgen}/bin/pwgen -s 20 1
        }
        makeBitcoinRPCPassword() {
          user=$1
          file=bitcoin-rpcpassword-$user
          HMACfile=bitcoin-HMAC-$user
          makePasswordSecret "$file"
          # Also regenerate an empty HMAC file, left by a failed run of an earlier version
          if [[ $file -nt $HMACfile || ! -s $HMACfile ]]; then
            writeSecret "$HMACfile" ${rpcauth} "$file"
          fi
        }
        makeCert() {
          name=$1
          # Add leading comma if not empty
          extraAltNames=''${2:+,}''${2:-}
          keyTmp=
          if isAbsent "$name-key"; then
            # Create new key and cert
            keyTmp=$(mktemp -- "$name-key.XXXXXX")
            doMakeCert -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$keyTmp"
            # Move the key after the cert. If this run stops in between,
            # the next run finds no key and creates both again.
            syncedRename "$keyTmp" "$name-key"
          else
            checkKey "$name-key" "clients that pinned the $name certificate"
            # lnd can't replace an expired cert in the read-only secrets dir.
            # Allow 30 days for a boot or another run of setup-secrets.
            local -r renewBeforeSeconds=$((30 * 24 * 60 * 60))
            # A missing, empty or broken cert also fails this check.
            if ! ${pkgs.openssl}/bin/openssl x509 -noout -in "$name-cert" \
                   -checkend "$renewBeforeSeconds" >/dev/null 2>&1 \
               || [[ $(cat "$name-cert-alt-names" 2>/dev/null) != "$extraAltNames" ]]; then
              # Create cert from existing key
              doMakeCert -key "$name-key"
            fi
          fi
        }
        doMakeCert() {
           # This fn uses global variables `name`, `extraAltNames` and `keyTmp`.
           # Like `writeSecret`, write to temp files and move them into place
           # only after success. openssl writes the files itself.
           local certTmp
           certTmp=$(mktemp -- "$name-cert.XXXXXX")
           # Keep the subject generic: a service name in it makes the cert stand out
           if ! ${pkgs.openssl}/bin/openssl req -x509 \
                  -sha256 -days 3650 "$@" -out "$certTmp" \
                  -subj "/CN=localhost" \
                  -addext "subjectAltName=DNS:localhost,IP:127.0.0.1$extraAltNames"; then
             rm -f -- "$certTmp" ''${keyTmp:+"$keyTmp"}
             exit 1
           fi
           syncedRename "$certTmp" "$name-cert"
           # After the cert: until this file matches, the next run rebuilds the cert
           writeSecret "$name-cert-alt-names" echo "$extraAltNames"
        }

        umask u=rw,go=
        ${builtins.concatStringsSep "\n" (builtins.attrValues cfg.generateSecretsCmds)}
      '';
    };
  };

  # Modules use the secrets dir unquoted in shell scripts and systemd settings,
  # where a space or `%` changes the path. systemd ignores namespace paths with
  # `..` parts, and prefix checks like tor-socks-proxy's need the normalized form.
  isSafeSecretsDir = dir: builtins.match "(/[A-Za-z0-9._+-]+)+" dir != null
    && builtins.match ".*/\\.\\.?(/.*)?" dir == null;
  # An interpolated path copies the dir to the world-readable store at evaluation,
  # a derivation or another string with context depends on store paths, and a
  # plain string in the store points into it. A Nix path value names a path on
  # the machine that evaluates the config.
  # Like `isRuntimePath` in ../unbeholden-lnurl.nix.
  secretsDirDefs = args.options.nix-bitcoin.secretsDir.definitionsWithLocations;
  copyingDefs = filter (def: !(isString def.value && !hasContext def.value)) secretsDirDefs;
  secretsDirInStore = copyingDefs != [] || hasContext cfg.secretsDir
    || cfg.secretsDir == builtins.storeDir || hasPrefix "${builtins.storeDir}/" cfg.secretsDir;
  # A plain string in the store can come from any of the winning definitions
  secretsDirStoreFiles = unique (map (def: def.file)
    (if copyingDefs != [] then copyingDefs else secretsDirDefs));

  cfg = config.nix-bitcoin;
  nbLib = config.nix-bitcoin.lib;
in {
  inherit options;

  config = {
    assertions = [
      { assertion = cfg.secretsSetupMethod != null;
        message = ''
          No secrets setup method has been defined.
          To fix this, choose one of the following:

           - Use one of the deployment methods in ${toString ./../deployment}

           - Set `nix-bitcoin.generateSecrets = true` to automatically generate secrets

           - Set `nix-bitcoin.secretsSetupMethod = "manual"` if you want to manually setup secrets
        '';
      }
      { assertion = !secretsDirInStore;
        message = ''
          nix-bitcoin.secretsDir must be a plain string of a path outside the Nix store, like
          "/var/lib/nix-bitcoin-secrets", so that it names the dir on the node. It's set in ${concatStringsSep ", " secretsDirStoreFiles}.
          An interpolated path, like "''${./secrets}", copies the dir into the world-readable
          Nix store when the config is evaluated, and a path inside a flake is in the store
          already. Keep the secrets in a dir on the node, outside the store.
        '';
      }
      # A path in the store fails only the assertion above
      { assertion = secretsDirInStore || isSafeSecretsDir cfg.secretsDir;
        message = ''
          nix-bitcoin.secretsDir is "${cfg.secretsDir}". It must be an absolute path of only
          the characters A-Z a-z 0-9 . _ / + -, without `.` or `..` parts, `//` or a trailing
          `/`. Modules use it unquoted in shell scripts and systemd settings, where a space or
          `%` changes the path.
          If only `.` parts, `//` or a trailing `/` are wrong, set the same dir without them,
          change options that name files under the old spelling, and deploy. Don't copy or
          delete anything.
          Otherwise, as root, copy the dir to a new path that doesn't exist yet and is outside
          the old dir, with `cp -aLT -- '<old dir>' <new dir>`. Into an existing dir, cp would
          overwrite its files. Copy before you deploy the new path, or setup-secrets, with
          nix-bitcoin.generateSecrets, makes new secrets there.
          For the other steps, see docs/upgrading/0.2.3.md.
        '';
      }
    ];

    # This target is active when secrets have been setup successfully.
    systemd.targets.nix-bitcoin-secrets = mkIf (cfg.secretsSetupMethod != "manual") {
      # This ensures that the secrets target is always activated when switching
      # configurations.
      # In this way `switch-to-configuration` is guaranteed to show an error
      # when activating the secrets target fails on deployment.
      wantedBy = [ "multi-user.target" ];
    };

    nix-bitcoin.setupSecrets = mkIf cfg.generateSecrets true;

    nix-bitcoin.secretsSetupMethod = mkIf cfg.setupSecrets "setup-secrets";

    # Operation of this service:
    #  - Set owner and permissions for all used secrets
    #  - Make all other secrets accessible to root only
    # For all steps make sure that no secrets are copied to the nix store.
    #
    systemd.services.setup-secrets = mkIf cfg.setupSecrets {
      requiredBy = [ "nix-bitcoin-secrets.target" ];
      before = [ "nix-bitcoin-secrets.target" ];
      # By default, a switch stops a changed unit, and so the target, before the activation.
      # A unit that wants the target and starts then would start the old script, and the
      # start after the reload would do nothing. This restarts it after the reload instead.
      stopIfChanged = false;
      serviceConfig = nbLib.defaultHardening // {
         Type = "oneshot";
         RemainAfterExit = true;
         # This unit only chowns, chmods and generates files in `secretsDir`.
         # It must map real uids to chown secrets to service users.
         PrivateUsers = false;
         CapabilityBoundingSet = [ "CAP_CHOWN" "CAP_FOWNER" "CAP_DAC_OVERRIDE" ];
         PrivateNetwork = true;
         RestrictAddressFamilies = "AF_UNIX";
         # `-`: a missing dir is reported by the script instead of failing
         # the namespace setup.
         ReadWritePaths = [ "-${cfg.secretsDir}" ];
         # `ProtectHome = true` would make a `secretsDir` below /home unreachable,
         # because ReadWritePaths can't be nested in inaccessible paths.
         ProtectHome = "read-only";
      } // optionalAttrs cfg.generateSecrets {
         # Runs outside the sandbox so that the dir exists when the
         # sandbox for the main script is set up.
         ExecStartPre = mkBefore [ "+${pkgs.coreutils}/bin/mkdir -p -m 0700 \"${cfg.secretsDir}\"" ];
      };
      script = ''
        ${optionalString cfg.generateSecrets ''
          mkdir -p "${cfg.secretsDir}"
          cd "${cfg.secretsDir}"
          chown root: .
          chmod 0700 .
          ${cfg.generateSecretsScript}
        ''}

        setupSecret() {
           file="$1"
           user="$2"
           group="$3"
           permissions="$4"
           allowEmpty="$5"
           if [[ ! -e $file ]]; then
             echo "Error: Secret file '$file' is missing"
             exit 1
           fi
           if [[ ! -f $file ]]; then
             echo "Error: Secret file '$file' is not a regular file"
             exit 1
           fi
           if [[ ! -s $file && $allowEmpty != true ]]; then
             echo "Error: Secret file '$file' is empty"
             exit 1
           fi
           chown -- "$user:$group" "$file"
           chmod -- "$permissions" "$file"
           processedFiles+=("$file")
        }

        dir="${cfg.secretsDir}"
        if [[ ! -e $dir ]]; then
          echo "Error: Secrets dir '$dir' is missing"
          exit 1
        fi
        chown root: "$dir"
        # No one else may add or swap entries while they are processed below.
        # This fails closed: if a step below fails (e.g. a declared secret is
        # missing), the dir stays 0700, so every service loses access to its
        # secrets, not only the service whose secret failed.
        chmod 0700 "$dir"
        cd "$dir"

        processedFiles=()
        ${
          concatStrings (mapAttrsToList (n: v: ''
            setupSecret ${n} ${v.user} ${v.group} ${v.permissions} ${boolToString v.allowEmpty}
          '') cfg.secrets)
        }

        isProcessed() {
          local f
          for f in "''${processedFiles[@]}"; do
            [[ $f == "$1" ]] && return 0
          done
          return 1
        }

        # Make all other files accessible to root only, including dotfiles.
        shopt -s dotglob nullglob
        for file in *; do
          isProcessed "$file" && continue
          if [[ -L $file ]]; then
            # chmod would follow the link and change its target
            chown -h root: -- "$file"
          else
            chown root: -- "$file"
            chmod 0440 -- "$file"
          fi
        done

        # Now make the secrets dir accessible to other users
        chmod 0751 "$dir"
      '';
    };
  };
}
