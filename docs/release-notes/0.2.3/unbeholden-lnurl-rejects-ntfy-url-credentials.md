#### Unbeholden LNURL rejects credentials in the ntfy URL

`services.unbeholden-lnurl` now rejects credentials in `settings.notifications.ntfy.url`,
like `https://user:password@ntfy.example.com`. The URL is in the world-readable Nix store.
With the password, every local user can log in to the ntfy server as that user. With an
ntfy token, the service ignored the credentials anyway. It also rejects a `?` in the URL
and in `topic`, because ntfy accepts credentials in the query. The ntfy topic is world-readable
too. On a public ntfy server, use a topic with access control and an ntfy token. See
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/unbeholden-lnurl-rejects-ntfy-url-credentials.md).
