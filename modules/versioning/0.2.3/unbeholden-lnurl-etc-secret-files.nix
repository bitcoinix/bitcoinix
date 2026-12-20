{ config, lib, ... }:

with lib;
let
  cfg = config.services.unbeholden-lnurl;
  nbLib = config.nix-bitcoin.lib;
  inherit (cfg) settings;
  # The service treats an empty value as unset, and the module drops null.
  # `or` also gives null for a null `ntfy` or `nostr`.
  isSet = value: value != null && value != "";
  ntfyTokenFile = settings.notifications.ntfy.token_file or null;
  # The secret files by setting, as the module's assertion names them, with
  # the kind of secret. Like the module, this skips an unset ntfy `token_file`.
  secrets = [
    { name = "verify_key_file"; file = settings.verify_key_file; kind = "verify"; }
    { name = "withdraw_secret_file"; file = settings.withdraw_secret_file; kind = "withdraw"; }
    { name = "nostr.private_key_file"; file = settings.nostr.private_key_file or null; kind = "nostr"; }
    { name = "notifications.ntfy.token_file"; file = if isSet ntfyTokenFile then ntfyTokenFile else null; kind = "ntfy"; }
  ] ++ mapAttrsToList (name: client: { name = "payments.clients.${name}.token_file";
    file = client.token_file or null; kind = "payments"; }) settings.payments.clients
  ++ mapAttrsToList (name: hook: { name = "notifications.webhooks.${name}.secret_file";
    file = hook.secret_file or null; kind = "webhook"; }) settings.notifications.webhooks;
  # As in ../../unbeholden-lnurl.nix, which starts a relative path at the data
  # dir. The notices of 0.2.2 and of inline secrets cover a path in the store.
  newlyRejected = file: let
    absolute = if hasPrefix "/" file then file else "${toString cfg.dataDir}/${file}";
  in isString file && !hasContext file
    && !hasPrefix "${builtins.storeDir}/" (nbLib.resolvePath absolute)
    && nbLib.storeOrEtcPath absolute;
  stored = filter (secret: newlyRejected secret.file) secrets;
  # What a local user can do with each kind of secret, and what a new one changes
  advice = {
    verify = ''
      With the verify key, a local user can look up any invoice of the node
      whose payment hash they know through the service, with its preimage
      once it's paid. A new key breaks the verify URLs of earlier invoices.
    '';
    withdraw = ''
      With the voucher secret and the voucher IDs from the config, a local user
      can claim the unclaimed vouchers. A new secret changes the URL of every
      voucher.
    '';
    nostr = ''
      With the Nostr key, a local user can sign zap receipts and other Nostr
      events as the key that your Lightning Addresses publish. A new key
      changes that key.
    '';
    ntfy = ''
      With the ntfy token, a local user can act as its ntfy user. They can post
      to your ntfy topic, and read your payment notifications if that user can
      read the topic. Make a new token at the ntfy server and delete the old
      one there.
    '';
    payments = ''
      With a payments token, a local user can pay from the node's Lightning
      balance, within the client's limits and `allowed_ips`. Give a new token
      to the client.
    '';
    webhook = ''
      With a webhook secret, a local user can sign requests that the receiver
      takes for the service's notifications. Give a new secret to the receiver.
    '';
  };
  kinds = unique (map (secret: secret.kind) stored);
  keys = filter (kind: elem kind [ "verify" "withdraw" "nostr" ]) kinds;
in
{
  condition = cfg.enable && stored != [];
  message = ''
    Unbeholden LNURL now rejects a secret file at a path through an
    `environment.etc` entry, or below a NixOS link into the store, like
    `/run/current-system`. This applies to ${concatMapStringsSep ", " (secret: secret.name) stored}.
    A path below such a link is in the store, and an entry with a `text`, a Nix
    path or a store source keeps the secret there too. Every local user could
    read these secrets there, and they stay there until garbage collection. If
    a secret was in the store, make a new one unless you trust every local
    user.
  '' + concatMapStrings (kind: advice.${kind}) kinds
  + ''
    In the change that moves a secret, remove every `environment.etc`
    entry that reads or holds it, since a Nix path as its source copies
    the secret into the store.
    Leave an entry that makes the secrets dir or a dir above it, like
    `environment.etc."nix-bitcoin-secrets"`, since other services read their
    secrets there too, and move the secret to its own file, as below.
    Install each secret with
    `install -o ${cfg.user} -g ${cfg.group} -m 400 <secret> <file>` in a new
    persistent file outside /etc, /run, the store and `nix-bitcoin.secretsDir`.
    A file that a secrets tool like agenix makes at each boot is fine. Set the
    setting to that path, as a string. The switch then restarts the service.
  '' + optionalString (keys != []) ''
    For a key, you can remove the setting instead, unless an `environment.etc`
    entry makes its default file or a dir above it. The service then reads the
    key from its default file in `nix-bitcoin.secretsDir`. bitcoinix generates
    a new key there if it generates your other secrets and the file doesn't
    exist yet. It keeps a key that's already in that file, so if you copied
    the key from there, make a new key there first, as docs/upgrading/0.2.2.md
    says.
  '' + optionalString (elem "nostr" kinds) ''
    If `nostr.private_key_file` was your only Nostr setting, keep
    `settings.nostr = {};`.
  '';
}
