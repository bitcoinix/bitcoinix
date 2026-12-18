#### Unbeholden LNURL rejects an inline voucher secret and ntfy token

`services.unbeholden-lnurl` now rejects a non-empty `settings.withdraw_secret` or
`settings.notifications.ntfy.token`, and an ntfy `token_file` in the Nix store. These put
the secret in the world-readable store. With the voucher secret and the voucher IDs from
the config, every local user can claim the unclaimed vouchers. With the ntfy token, they
can post to your ntfy topic. See
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/unbeholden-lnurl-rejects-inline-secrets.md).
