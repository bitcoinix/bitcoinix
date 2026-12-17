{ config, lib, ... }:

with lib;
let
  cfg = config.services.unbeholden-lnurl;
  nbLib = config.nix-bitcoin.lib;
  inherit (cfg) settings;
  # The key settings with their default secrets, as `keyFiles` in
  # ../../unbeholden-lnurl.nix
  keyFiles = {
    verify_key_file =
      { secret = "unbeholden-lnurl-verify"; file = settings.verify_key_file; };
    withdraw_secret_file =
      { secret = "unbeholden-lnurl-withdraw"; file = settings.withdraw_secret_file; };
    "nostr.private_key_file" =
      { secret = "unbeholden-lnurl-nostr"; file = settings.nostr.private_key_file or null; };
  };
  # The path that the service opens, as `normalize` in ../../unbeholden-lnurl.nix
  resolve = file: nbLib.resolvePath
    (if hasPrefix "/" file then file else "${toString cfg.dataDir}/${file}");
  # As in ./unbeholden-lnurl-secret-files-in-the-store.nix, which covers the rest
  isRuntimePath = file: isString file && !hasContext file
    && !hasPrefix "${builtins.storeDir}/" (resolve file);
  defaultFile = key: resolve "${config.nix-bitcoin.secretsDir}/${key.secret}";
  # The keys whose default file 0.2.1 declared and the module now doesn't
  custom = attrNames (filterAttrs (_: key: key.file != null && isRuntimePath key.file
    && resolve key.file != defaultFile key) keyFiles);
  # Removing the only Nostr setting makes `nostr` null, which turns off zap
  # receipts and the Nostr key
  nostrAdvice = optionalString (elem "nostr.private_key_file" custom)
    "If `nostr.private_key_file` was your only Nostr setting, keep `nostr = {}`.\n";
in
{
  # Nix can't see where a deployed link leads, so this names every key setting
  # with another path, as ../0.1.3/setup-secrets-sandbox.nix does for its group
  condition = cfg.enable && config.nix-bitcoin.secretsSetupMethod != "manual"
    && custom != [];
  message = ''
    bitcoinix now declares the default file of an Unbeholden LNURL key in
    `nix-bitcoin.secretsDir` as a secret only while the key's setting names that file.
    This applies to ${concatStringsSep ", " custom}. For these keys, setup-secrets
    makes the default file readable only by root, or NixOps stops sending it. If
    a setting's path leads to such a file, through a symlink or a hard link, the
    service can't read that key. If the path leads to the default file of its
    own key, remove the setting before you deploy.
    ${nostrAdvice}Keep the file, and don't delete or rotate the key. bitcoinix
    then manages the file again, and the service reads the same key. If you
    already deployed, remove the setting and deploy again. The file still holds
    the key. If the path leads to the default file of another key, copy that
    file with
    `install -o ${cfg.user} -g ${cfg.group} -m 400 <default file> <file>` to a
    persistent file outside /run, the store and `nix-bitcoin.secretsDir`, and
    set the setting to that path before you deploy. If the path leads into the
    Nix store, the secret is exposed. Make a new secret as the section
    "Unbeholden LNURL rejects secret files in the Nix store" of
    docs/upgrading/0.2.2.md says. If the path leads to any other file, you
    don't need to change anything.
  '';
}
