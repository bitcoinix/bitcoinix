{ config, options, lib, ... }:
let
  dir = config.nix-bitcoin.deployment.secretsDir;
  # Like `secretsDirInStore` in ../secrets/secrets.nix, for the dir on the machine
  # that deploys. NixOps opens the dir by its text, so only the text counts, not
  # its context. `/. +` resolves `.` and `..` parts and `//`.
  normalized = toString (/. + builtins.unsafeDiscardStringContext dir);
  inStore = normalized == builtins.storeDir
    || lib.hasPrefix "${builtins.storeDir}/" normalized;
  files = lib.unique (map (def: def.file)
    options.nix-bitcoin.deployment.secretsDir.definitionsWithLocations);
in
{
  nix-bitcoin.secretsSetupMethod = "nixops";

  assertions = [
    { assertion = !inStore;
      message = ''
        nix-bitcoin.deployment.secretsDir must be a plain string of a dir outside the Nix store,
        on the machine that deploys. It's set in ${lib.concatStringsSep ", " files}.
        Every local user of that machine can read the store. An interpolated path, like
        "''${./secrets}", copies the dir into the store when the config is evaluated, and a path
        inside a flake is in the store already. Use a plain string or `toString` of a path outside
        a flake, and remove the secrets from the flake source too. Unless you trust every local
        user of that machine, treat these secrets as known to them.
      '';
    }
  ];

  deployment.keys = builtins.mapAttrs (n: v: {
    keyFile = "${config.nix-bitcoin.deployment.secretsDir}/${n}";
    destDir = config.nix-bitcoin.secretsDir;
    inherit (v) user group permissions;
  }) config.nix-bitcoin.secrets;

  # nixops makes the secrets directory accessible only for users with group 'key'.
  # For compatibility with other deployment methods besides nixops, we forego the
  # use of the 'key' group and make the secrets dir world-readable instead.
  # This is safe because all containing files have their specific private
  # permissions set.
  systemd.services.allowSecretsDirAccess = {
    requires = [ "keys.target" ];
    after = [ "keys.target" ];
    script = "chmod o+x ${config.nix-bitcoin.secretsDir}";
    serviceConfig.Type = "oneshot";
  };

  systemd.targets.nix-bitcoin-secrets = {
    requires = [ "allowSecretsDirAccess.service" ];
    after = [ "allowSecretsDirAccess.service" ];
  };
}
