#### Unbeholden LNURL rejects secret files through environment.etc

`services.unbeholden-lnurl` now rejects a secret file at a path through an `environment.etc`
entry, whatever its source, and a path below a NixOS link into the store, like
`/run/current-system`. This applies to the payments `token_file`, the webhook
`secret_file`, the ntfy `token_file`, `verify_key_file`, `withdraw_secret_file` and
`nostr.private_key_file`. An entry with a `text`, a Nix path or a store source kept these
secrets in the store, where every local user could read them. Point each setting straight
at the file. See
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/unbeholden-lnurl-rejects-etc-secret-files.md).
