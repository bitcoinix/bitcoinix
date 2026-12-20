{ config, lib, ... }:

with lib;
let
  cfg = config.services.unbeholden-lnurl;
  nbLib = config.nix-bitcoin.lib;
  inherit (cfg) settings;
  inherit (settings.notifications) ntfy;
  # As in ../0.2.2/unbeholden-lnurl-secret-files-in-the-store.nix
  isRuntimePath = file: let
    absolute = if hasPrefix "/" file then file else "${toString cfg.dataDir}/${file}";
  in isString file && !hasContext file
    && !hasPrefix "${builtins.storeDir}/" (nbLib.resolvePath absolute);
  # The service treats an empty value as unset, and the module drops null.
  # `or` also gives null for a null `ntfy`.
  isSet = value: value != null && value != "";
  # As the module's assertions. Unlike a payments client, ntfy works without a
  # token, so a missing `token_file` is fine.
  withdraw = isSet (settings.withdraw_secret or null);
  ntfyInline = isSet (ntfy.token or null);
  ntfyFile = isSet (ntfy.token_file or null) && !isRuntimePath ntfy.token_file;
  ntfyToken = ntfyInline || ntfyFile;
  # The settings that put a secret in the store
  stored = optional withdraw "withdraw_secret"
    ++ optional ntfyInline "notifications.ntfy.token"
    ++ optional ntfyFile "notifications.ntfy.token_file";
  withdrawAdvice = optionalString withdraw ''
    If you have vouchers, a local user can claim the unclaimed ones with the
    voucher secret and the voucher IDs from the config.
    Remove `withdraw_secret`. With vouchers, if you set `withdraw_secret_file`
    to null or `""`, remove that too. The service then reads the voucher
    secret from the file that `withdraw_secret_file` names. bitcoinix
    generates the voucher secret in its default file,
    `unbeholden-lnurl-withdraw` in `nix-bitcoin.secretsDir`, if it generates
    your other secrets. At another `withdraw_secret_file`, put the secret
    there yourself. A new secret changes the URL of every voucher. Unless you
    trust every local user, use a new secret. Otherwise put the same secret in
    that file, or with krops or NixOps in your deployment's copy of it, before
    you deploy.
  '';
  ntfyAdvice = optionalString ntfyToken ''
    With the ntfy token, a local user can act as its ntfy user. They can post
    to your ntfy topic, and read your payment notifications if that user can
    read the topic.
    Unless you trust every local user, make a new token at the ntfy server and
    delete the old one there. Copy the token with
    `install -o ${cfg.user} -g ${cfg.group} -m 400 <secret> <file>` to a
    persistent file outside /run, the store and `nix-bitcoin.secretsDir`, and
    set `token_file` to that path, as a string, instead of `token` or a Nix
    path. A file that a secrets tool like agenix makes at each boot is fine.
  '';
in
{
  condition = cfg.enable && stored != [];
  message = ''
    Unbeholden LNURL now rejects an inline voucher secret and an ntfy token in
    the Nix store. This applies to ${concatStringsSep ", " stored}. Every local
    user can read these secrets in the store, and they stay there until
    garbage collection.
  '' + withdrawAdvice + ntfyAdvice;
}
