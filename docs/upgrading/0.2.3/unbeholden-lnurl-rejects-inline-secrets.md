#### Unbeholden LNURL rejects an inline voucher secret and ntfy token

A non-empty `services.unbeholden-lnurl.settings.withdraw_secret` or
`notifications.ntfy.token` now fails evaluation, and so does an ntfy `token_file` in the
Nix store, like `./ntfy-token` or a string that starts with `/nix/store/`. A null or empty
value passes this check, as before. Every local user could read these secrets in the store.
They stay there until you delete the system generations that use them and collect the
garbage. With the voucher secret and the voucher IDs from the world-readable config, a
local user can claim the unclaimed vouchers. With the ntfy token, they can act as its
ntfy user. They can post to your ntfy topic, and read your payment notifications if that
user can read the topic.

Remove `withdraw_secret`. The service then reads the voucher secret from the file that
`withdraw_secret_file` names. Without `withdraw_secret`, that defaults to
`unbeholden-lnurl-withdraw` in the [secrets dir](../../configuration.md#secrets-dir), as
before. With vouchers, if you set `withdraw_secret_file` to null or `""`, remove that
too. With krops, the default file is in the `secrets/` directory in your deployment
directory, and with NixOps in `nix-bitcoin.deployment.secretsDir`. If a tool like agenix
installs the file, put the secret in the tool's source of it.

Unless you trust every local user, use a new secret. bitcoinix generates it only in the
default file, if that file doesn't exist yet, with the krops deployment shell or
`nix-bitcoin.generateSecrets = true`. krops does this in the local `secrets/` directory
when you deploy, and `generateSecrets` on the node when the new config activates. At
another `withdraw_secret_file`, or without these, as with NixOps or
`nix-bitcoin.secretsSetupMethod = "manual"`, write a new key to the file yourself before
you deploy, for example with `openssl rand -hex 32`. With manual setup, also set the
owner and mode of the default file, as for your other secrets. setup-secrets doesn't
set up another `withdraw_secret_file`, so install that in a persistent file, see below.

bitcoinix keeps a default file that already exists. It may hold the exposed secret, for
example if you read `withdraw_secret` from it with `builtins.readFile` or copied it from
there. If it holds the secret from `withdraw_secret`, write a new key over it before you
deploy. Where bitcoinix generates the secret, you can delete the file instead, so that
you get a new one. With krops, the file is in the `secrets/` directory in your deployment
directory, with NixOps in `nix-bitcoin.deployment.secretsDir`, and otherwise on the node.

A new secret gives every voucher a new URL, and the old URLs stop working. Claimed
vouchers stay claimed. Run `sudo unbeholden-lnurl-vouchers` to print the new URLs of the
unclaimed vouchers.

If you trust every local user, you can keep the secret and the voucher URLs. Write the
value of `withdraw_secret` to the file before you deploy, and set its owner and mode as
for a new secret. The service trims whitespace from the file, but not from
`withdraw_secret`. If the value starts or ends with whitespace, for example a newline from
`builtins.readFile`, the file can't hold the same secret, so the voucher URLs change.
With vouchers, the service needs at least 32 bytes in the file. If fewer remain after
trimming, it doesn't start, so use a new secret.

For the ntfy token, unless you trust every local user, make a new token at your ntfy
server and delete the old one there. Install the token in a persistent file, as below, set
`notifications.ntfy.token_file` to its path, as a string, and remove `token`.

Put the ntfy token, or the secret at another `withdraw_secret_file`, in a persistent file
outside `/run`, the store and `nix-bitcoin.secretsDir`, and make it readable only by the
service user:

```bash
install -o unbeholden-lnurl -g unbeholden-lnurl -m 400 <secret> <file>
```

If you changed `services.unbeholden-lnurl.user` or `group`, use these instead. A file that
a secrets tool like agenix makes at each boot is fine too. Keep the file out of the dirs
that the service's sandbox hides, see
[Unbeholden LNURL](../../service/unbeholden-lnurl.md).
