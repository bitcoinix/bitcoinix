#### Unbeholden LNURL rejects secret files through environment.etc

A secret file of `services.unbeholden-lnurl.settings` at a path through an
`environment.etc` entry, for the file or one of its dirs, now fails evaluation, whatever
the entry's source or `mode`. So does a path below a NixOS link into the store:
`/run/current-system`, `/run/booted-system`, `/etc/static` and the profiles and GC roots
in `/nix/var/nix`. This applies to `verify_key_file`, `withdraw_secret_file`,
`nostr.private_key_file`, `notifications.ntfy.token_file`,
`payments.clients.<name>.token_file` and `notifications.webhooks.<name>.secret_file`.

An entry with a `text`, or a Nix path like `./token` or a store path as its `source`,
keeps the file in the world-readable store, also with a `mode`. If a secret was in the
store this way or below such a link, every local user could read it there. It stays there
until you delete the system generations that use it and collect the garbage.

- With the verify key, a local user can look up any invoice of the node whose payment
  hash they know through the service, with its preimage once it's paid.
- With the voucher secret and the voucher IDs from the world-readable config, they can
  claim the unclaimed vouchers.
- With the Nostr key, they can sign zap receipts and other Nostr events as the key that
  your Lightning Addresses publish.
- With the ntfy token, they can act as its ntfy user. They can post to your ntfy topic,
  and read your payment notifications if that user can read the topic.
- With a payments token, they can pay from the node's Lightning balance within the
  client's limits and `allowed_ips`.
- With a webhook secret, they can sign webhook calls that its receiver accepts.

For a secret that was in the store, make a new one unless you trust every local user. Make
a new ntfy token at your ntfy server and delete the old one there. Give a new payments
token or webhook secret to its client or receiver. In the change that moves a secret,
remove every `environment.etc` entry that reads or holds it, since an entry with a Nix
path as its source copies its file into the store at each evaluation. Leave an entry that
makes the secrets dir or a dir above it, like `environment.etc."nix-bitcoin-secrets"`,
since other services read their secrets there too, and move the secret to its own file, as
below.

For a key, you can instead remove the setting and use its default file, unless an
`environment.etc` entry makes that file or a dir above it. Follow the steps in
[Unbeholden LNURL rejects secret files in the Nix store](../0.2.2.md#unbeholden-lnurl-rejects-secret-files-in-the-nix-store),
which also say what a new key changes. bitcoinix keeps a key that's already in its
default file, so if you copied the key from there, make a new key there too, as these
steps say.

If an `environment.etc` entry made the default file of a key, like
`environment.etc."nix-bitcoin-secrets/unbeholden-lnurl-verify"`, don't use the default
file. Removing the entry leaves the units unchanged, so the switch deletes the file, but
it doesn't run setup-secrets or restart the service, and without secret generation
setup-secrets then fails. Install a new key in a new persistent file, as below, set the
setting to that path, and remove the entry. The new path makes the switch restart the
service, and bitcoinix then no longer needs the default file.

Install each secret, new or old, in a new persistent file outside `/etc`, `/run`, the
store and `nix-bitcoin.secretsDir` that only the service user can read:

```bash
install -o unbeholden-lnurl -g unbeholden-lnurl -m 400 <secret> <file>
```

If you changed `services.unbeholden-lnurl.user` or `group`, use these instead. A file that
a secrets tool like agenix makes at each boot is fine too. Set the setting to the path of
that file, as a string, and remove the `environment.etc` entry, unless it makes the
secrets dir or a dir above it. A file at a path that an
entry managed goes away with the entry, so use a new path. The new path changes the
service, so the switch restarts it. Keep the file out of the dirs that the service's
sandbox hides, see [Unbeholden LNURL](../../service/unbeholden-lnurl.md). The service
reads its secret files when it starts, so after you replace the secret in the file that
the setting names, restart it with `systemctl restart unbeholden-lnurl`. If a secrets tool
makes the file, put the new secret in the tool's source, or the tool brings back the old
one.

The module can't see a store file that tmpfiles rules, activation scripts or hand-made
symlinks put somewhere else. If `cd <dataDir> && readlink -f <path>` prints a path in
`/nix/store` for one of these settings, the secret is in the store too, so move it the
same way. `<dataDir>` is `services.unbeholden-lnurl.dataDir`, `/var/lib/unbeholden-lnurl`
by default. `readlink` finds only links. A tmpfiles rule or an activation script that
holds a secret in its text puts the secret itself in the store, so don't write secrets
that way.
