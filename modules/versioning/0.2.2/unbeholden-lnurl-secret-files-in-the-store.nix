{ config, lib, ... }:

with lib;
let
  cfg = config.services.unbeholden-lnurl;
  nbLib = config.nix-bitcoin.lib;
  inherit (cfg) settings;
  # The files by name, as the module's assertion names them
  secretFiles = {
    inherit (settings) verify_key_file withdraw_secret_file;
    "nostr.private_key_file" = settings.nostr.private_key_file or null;
  } // mapAttrs' (name: client: nameValuePair "payments.clients.${name}.token_file"
    (client.token_file or null)) settings.payments.clients
  // mapAttrs' (name: hook: nameValuePair "notifications.webhooks.${name}.secret_file"
    (hook.secret_file or null)) settings.notifications.webhooks;
  # As in ../../unbeholden-lnurl.nix. It rejects a path value or derivation, a
  # string with store context, and a string that resolves into the store, from
  # the service's working dir for a relative path.
  isRuntimePath = file: let
    absolute = if hasPrefix "/" file then file else "${toString cfg.dataDir}/${file}";
  in isString file && !hasContext file
    && !hasPrefix "${builtins.storeDir}/" (nbLib.resolvePath absolute);
  stored = attrNames (filterAttrs (_: file: file != null && !isRuntimePath file) secretFiles);
in
{
  condition = cfg.enable && stored != [];
  message = ''
    Unbeholden LNURL now rejects a secret file in the Nix store. This applies
    to ${concatStringsSep ", " stored}. Every local user could read these files
    in the store, and they stay there until garbage collection. With the
    voucher secret, anyone can claim the unclaimed vouchers. Unless you trust
    every local user, make new secrets. For a key, delete its default file in
    `nix-bitcoin.secretsDir`, with krops in the `secrets/` dir of your
    deployment, or with NixOps in `nix-bitcoin.deployment.secretsDir`, and
    remove its setting. bitcoinix keeps a key that's already in that file.
    With the krops deployment shell, bitcoinix then generates a new key when
    you deploy. With NixOps, write a new key there, and NixOps sends it when
    you deploy. With `nix-bitcoin.generateSecrets = true`, run
    `systemctl restart setup-secrets` before you deploy, which generates it.
    Otherwise write a new key to the file before that restart, for example
    with `openssl rand -hex 32`. With `secretsSetupMethod = "manual"`, set
    its owner and mode yourself instead of the restart. If a tool like agenix
    installs the file, put the new key in the tool's source of it, or the
    tool installs the old key again. Remove `withdraw_secret` too, if it's
    set. If `nostr.private_key_file` was your only Nostr setting, keep
    `nostr = {}`. A new key breaks the verify URLs of earlier invoices
    (`verify_key_file`), changes the URL of every voucher
    (`withdraw_secret_file`), or changes the Nostr key that signs zap receipts
    and that the Lightning Addresses publish (`nostr.private_key_file`). Give a
    new payments token or webhook secret to its client or receiver too. To keep
    a secret, or to place a new token or webhook secret, copy it with
    `install -o ${cfg.user} -g ${cfg.group} -m 400 <secret> <file>` to a file
    outside the store and `nix-bitcoin.secretsDir`, and set the setting to
    that path, as a string. No other user may read the file or its backups.
    The same secret keeps everything as it was.
  '';
}
