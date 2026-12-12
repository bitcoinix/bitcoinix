#### Unbeholden LNURL rejects secret files in the Nix store

`services.unbeholden-lnurl.settings.verify_key_file`, `withdraw_secret_file`,
`nostr.private_key_file`, `payments.clients.<name>.token_file` and
`notifications.webhooks.<name>.secret_file` must now be the path of a runtime file, as a
string. A file in the Nix store, like `"${./verify-key}"` or a string that starts with
`/nix/store/`, now fails evaluation. This also applies to a relative path, which the
service opens from its data dir, `services.unbeholden-lnurl.dataDir`.

Every local user could read these files in the store. They stay there until you delete
the system generations that use them and collect the garbage. With the voucher secret
and the voucher IDs from the world-readable config, anyone who reaches the service can
claim the unclaimed vouchers. With a payments token, they can pay from the node's
Lightning balance within the client's limits. With a webhook secret, they can sign
webhook calls that its receiver accepts. Unless you trust every local user, make new
secrets.

To make a new key, delete its default file in the
[secrets dir](../../configuration.md#secrets-dir), `unbeholden-lnurl-verify`,
`unbeholden-lnurl-withdraw` or `unbeholden-lnurl-nostr`, and remove the setting.
bitcoinix keeps a key that's already in that file. bitcoinix 0.2.1 declared these secrets
even when the setting named another file, so the file can hold an old key. A deployment
runs `setup-secrets` again only with krops or when its unit changes. So the next step
depends on your setup.

- With the krops deployment shell, delete the file in the `secrets/` directory in your
  deployment directory, from which krops copies the secrets to the node. bitcoinix
  generates a new key when you deploy.
- With `nix-bitcoin.generateSecrets = true`, delete the file on the node and run
  `systemctl restart setup-secrets` before you deploy. This generates the new key.
- If you supply secrets yourself and `setup-secrets` sets them up, write a new key to
  that file, as 32 random bytes in hex, for example with `openssl rand -hex 32`. Then run
  `systemctl restart setup-secrets`, which gives the file to the service user, and deploy.
- With `nix-bitcoin.secretsSetupMethod = "manual"`, write a new key to that file, and set
  its owner and mode yourself, as for your other secrets.
- With NixOps, write a new key to the file in `nix-bitcoin.deployment.secretsDir` on the
  machine that you deploy from, and deploy. NixOps sends the keys with each deployment.

If a tool like agenix installs that file, put the new key in the tool's source of the
file. Otherwise the tool installs the old key again when you deploy.

If you set `settings.withdraw_secret`, remove it too. While it's set,
`withdraw_secret_file` has no default, and the service keeps using the inline secret,
which is in the store too. If `nostr.private_key_file` was your only setting under
`nostr`, keep `services.unbeholden-lnurl.settings.nostr = {};`. Without it, `nostr` is
null, and the service stops sending zap receipts and publishing `nostrPubkey`. Put a new
payments token or webhook secret in a file, as shown below, and give it to its client or
receiver.

This is what a new secret changes.

- `verify_key_file`: the LUD-21 verify URLs that the service returned with earlier
  invoices stop working. Payments to the Lightning Addresses and the verify URLs of new
  invoices work.
- `withdraw_secret_file`: every voucher gets a new URL, and the old URLs stop working.
  Claimed vouchers stay claimed. Run `sudo unbeholden-lnurl-vouchers` to print the new
  URLs of the unclaimed vouchers.
- `nostr.private_key_file`: the new key signs zap receipts, and the Lightning Addresses
  publish it as `nostrPubkey`.
- `token_file` and `secret_file`: the payments client or the webhook receiver needs the
  new value.

If you trust every local user, you can keep a secret. The same secret keeps everything
as it was. Copy it with `install` to a file outside the store that only the service user
can read, and set the setting to the path of that file.

```bash
install -o unbeholden-lnurl -g unbeholden-lnurl -m 400 <file in the store> <file>
```

If you changed `services.unbeholden-lnurl.user` or `group`, use these instead. A plain
`cp` from the store gives the copy mode 0444, so every local user can read it. No other
user may read the file or its backups. Keep the file out of `nix-bitcoin.secretsDir` and
out of the dirs that the service's sandbox hides, see
[Unbeholden LNURL](../../service/unbeholden-lnurl.md). To let bitcoinix manage a key
that you keep, copy it over its default file in the secrets dir instead, and remove the
setting. bitcoinix then keeps this key. With krops, copy it to the `secrets/` directory in
your deployment directory, and with NixOps to `nix-bitcoin.deployment.secretsDir`.
Otherwise run `systemctl restart setup-secrets` before you deploy, or with
`secretsSetupMethod = "manual"`, set the owner and mode yourself.
