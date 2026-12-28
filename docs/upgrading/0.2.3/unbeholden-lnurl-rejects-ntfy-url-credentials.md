#### Unbeholden LNURL rejects credentials in the ntfy URL

Credentials in `services.unbeholden-lnurl.settings.notifications.ntfy.url`, like
`https://user:password@ntfy.example.com`, now fail evaluation. So does a user name without
a password, like `https://user@ntfy.example.com`. An `@` in the path of the URL still
passes. A `?` in the URL or in `topic` fails too, because the service posts to
`<url>/<topic>` and ntfy accepts credentials in the query, like
`topic = "payments?auth=<base64>"`. Every local user could read the credentials in the Nix
store. They stay there until you delete the system generations that use them and collect
the garbage. With the password, a local user can log in to the ntfy server as that user.
They can post to the user's topics, and read them if the user may. With a non-empty token
in `token` or `token_file`, the service sent the token and ignored a user name and
password in the URL. It still sent a query.

The module rejects every query, also one that only sets ntfy options, like
`topic = "payments?priority=high"`. These options have no replacement in the module. If the
query held no credentials, remove it. You don't need the steps below.

Unless you trust every local user, change the password at the ntfy server, or delete the
token there if the URL or topic holds one. Remove the credentials and the query from the
URL and the topic. If the topic needs a login, make an access token for the user at the
ntfy server. Install the token as a runtime file outside the store and
`nix-bitcoin.secretsDir`, readable only by the service user.

```bash
install -o unbeholden-lnurl -g unbeholden-lnurl -m 400 <token> <file>
```

Then set `notifications.ntfy.token_file` to the file's path, as a string. The service sends
it only as a bearer token. If a reverse proxy in front of ntfy checks a user name and
password (basic auth), the credentials in the URL have no replacement. If you changed
`services.unbeholden-lnurl.user` or `group`, use these instead. Keep the file out of the
dirs that the service's sandbox hides, see
[Unbeholden LNURL](../../service/unbeholden-lnurl.md).
