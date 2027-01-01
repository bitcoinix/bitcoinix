# Unbeholden LNURL

> The examples assume the `secure-node.nix` preset; see [Using services](../services.md).

[Unbeholden LNURL](https://github.com/unbeholdendev/unbeholden-lnurl) serves Lightning
Addresses through your local LND or Core Lightning node.

```nix
services.unbeholden-lnurl = {
  enable = true;
  backend = "lnd";
  settings.addresses.satoshi = {
    description = "Lightning payments";
    min_sendable = 1000;
    max_sendable = 1000000000;
  };
};
```

Use `backend = "clightning";` for Core Lightning. The module enables the selected node and
creates credentials limited to the RPCs needed by the configured features. Core
Lightning revokes the service's rune when you disable the service or switch it to LND.
When Core Lightning starts with a new or older database, for example after a recovery,
the service gets a new rune, and the old one stays valid: its ID can now belong to
another rune, so bitcoinix doesn't revoke it.

The HTTP listener defaults to `127.0.0.1:8081`. Put an HTTPS reverse proxy in front
for a public Lightning Address. Set `settings.trusted_proxies` to the proxy's IP
addresses or CIDRs if it forwards `X-Forwarded-Host` or `X-Forwarded-For`.
With namespace isolation, use the service's namespace address as the proxy target.
Onion domains can use HTTP through `nix-bitcoin.onionServices.unbeholden-lnurl.enable`.

`settings.withdraw` defines vouchers, `settings.payments.clients` the clients of the
payments API, `settings.notifications.ntfy` and `settings.notifications.webhooks` payment
notifications, and `settings.nostr = {};` zap receipts. Amounts are in
millisatoshis. `settings` takes the keys of the
[example config](https://github.com/unbeholdendev/unbeholden-lnurl/blob/main/config.example.yaml),
except `listen`, `state_dir` and the node connection, which the module sets.

The config is world-readable in the Nix store. Store ntfy and payments API tokens and
webhook signing keys in persistent files readable only by the `unbeholden-lnurl` user, and
set their `token_file` or `secret_file` to the path, as a string. The service opens a
relative path from its data dir, `services.unbeholden-lnurl.dataDir`. The module rejects
`token` for ntfy and payments clients, `secret` for webhooks, and Nix paths such as
`./token`, which copy the file into the store. It also rejects credentials in the ntfy URL,
and a `?` in the ntfy URL or topic, since ntfy accepts credentials in the query. The
module doesn't generate the tokens and keys, since the receiving service or client needs
the same value. On a public ntfy server, anyone who knows the topic can read the
notifications, and every local user can read the topic in the store. So use a topic with
access control, and set `token_file` to the file with an ntfy access token that may post
to it. Don't put tokens in webhook URLs, for example in the query. The URL is
world-readable, and the service signs every webhook with its `secret_file`, so the
receiver can check that instead. The module generates persistent verification,
voucher and Nostr keys through Bitcoinix secrets. It rejects `settings.withdraw_secret`,
which would put the voucher secret in the world-readable store.
A `verify_key_file`, `withdraw_secret_file` or `nostr.private_key_file` with another
path also skips that key. The module resolves `.` and `..` in these paths, but it
follows no symlink except `/var/run`. So a symlink to the default file counts as another
path, and the secrets setup makes the default file readable only by root. Then you
provide the file, as a runtime path, and you back it up. Make the file readable only by
the `unbeholden-lnurl` user, for example with
`install -o unbeholden-lnurl -g unbeholden-lnurl -m 400 <key> <file>`, and let no other
user read its backups. Keep it out of
`nix-bitcoin.secretsDir`, where the secrets setup makes every file that Bitcoinix
doesn't manage readable only by root, and out of dirs that the service's sandbox hides,
like `/home`, `/run/user` and `/tmp`. A file that you install by hand in `/run` is gone
after a reboot, so put one there only if a secrets tool like agenix makes it at each boot.

For all these files, the module also rejects a path through an `environment.etc` entry,
whatever its source, and a path below a NixOS link into the store, like
`/run/current-system`, `/run/booted-system`, `/etc/static` or a profile or GC root in
`/nix/var/nix`. An entry with a `text`, a Nix path or a store source keeps the file in the
store, so point the setting straight at the file instead. The service reads its secret
files when it starts, so after you replace the secret in the file that the setting names,
restart it with `systemctl restart unbeholden-lnurl`. If a secrets tool makes the file,
put the new secret in the tool's source. The module can't see a store file
that tmpfiles rules, activation scripts or hand-made symlinks put somewhere else. A
tmpfiles rule or an activation script that holds the secret in its text puts the secret
in the store too. So don't make secret files that way.

To print the unclaimed vouchers with their URLs, run `sudo unbeholden-lnurl-vouchers`.

Keep `/var/lib/unbeholden-lnurl` and the generated secrets across upgrades. This
preserves voucher claims, settlement cursors and zap receipts. Changing a voucher
secret changes its URLs; changing the verification key invalidates old verify URLs.
Treat voucher URLs as bearer secrets. A restored backup restores the voucher secret
but not the claims made since the backup, so those vouchers can be claimed again.
It also rolls back `payments.json`: daily budgets reset, and a client that retries a
Lightning Address payment with the same ID after the restore gets paid again.

With vouchers or payments clients, the service can pay any invoice from the node's
Lightning balance (LND `SendPaymentV2`, Core Lightning `pay`). Only the service itself
enforces the voucher amounts and the clients' limits. A client without `max_payment` and
`daily_budget` can spend the whole balance, and a client without `allowed_ips` accepts
requests from any address.

The payments API runs on the same listener as the Lightning Addresses:

- Don't route `/payments` through a public reverse proxy.
- The onion service forwards the whole listener, `/payments` included. Anyone with the
  onion address and a client's token can pay. Tor connects from the onion target address,
  `127.0.0.1` by default, or with namespace isolation from the host's bridge address,
  which every host process uses. For another target in `127.0.0.0/8`, Linux connects
  from `127.0.0.1` unless that target is assigned to an interface, so the check below
  covers both addresses. `allowed_ips` and `trusted_proxies` can't tell onion
  clients from local processes that connect from this address.
- With the onion service, a payments client's `allowed_ips` must exclude the address Tor
  connects from, or onion clients pass it. `settings.trusted_proxies` must exclude it too,
  or an onion client can send `X-Forwarded-For` with an allowed address and pass any
  `allowed_ips`. Evaluation fails if either contains it, also as part of a range such as
  `127.0.0.0/8`. Both lists take one numeric IPv4 or IPv6 address or CIDR per
  entry. Host names and IPv6 zone IDs fail evaluation even without an onion service.
  With namespace isolation, the bitcoinix nginx service connects from its own
  namespace's address, so listing it in `trusted_proxies` is safe. A reverse proxy in
  the host namespace, or any proxy without namespace isolation, connects from the same
  address as Tor.
- Without [network namespace isolation](../configuration.md#network-namespace-isolation),
  the listener is plain HTTP on the host's loopback address. While the service is down,
  for example during a restart, or while it connects to its node at startup, another
  local user can listen on its port and receive the tokens that clients send. Enable
  namespace isolation if you use payments clients.

The module also warns about payments clients without namespace isolation, and about
clients without `allowed_ips` while the onion service is enabled.

Rate limits apply per client address. Behind the onion service every client comes
from Tor's address, so they all share one limit, and one client can use it up.

Set `services.unbeholden-lnurl.tor.proxy = true;` to send notifications, webhooks, Nostr
publishing and the payments API's Lightning Address lookups through Tor. Without the
proxy, the service can't pay onion Lightning Addresses, or addresses whose server has a
private IP address. The local node connection stays
direct. Zap receipts go to relays that the payer chooses, so without the proxy anyone who
pays a zap learns the node's IP address, even when the Lightning Address is published
only as an onion. Likewise, without the proxy, paying a Lightning Address through the payments
API tells that address's server the node's IP address.
