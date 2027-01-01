# BTCPay Server

> The examples assume the `secure-node.nix` preset; see [Using services](../services.md).

BTCPay Server listens on localhost by default. Connect to it through an SSH tunnel, then
open `http://localhost:23000` in your browser:

```
ssh -L 23000:127.0.0.1:23000 operator@bitcoin-node
```

With `netns-isolation`, BTCPay Server listens in its own network namespace. Use the address
from `nodeinfo | jq -r .btcpayserver.local_address` instead, e.g. `169.254.1.24:23000`.

BTCPay Server reaches onion addresses, such as onion Lightning Addresses for payouts, only
through the Tor client (`services.tor = { enable = true; client.enable = true; };`), which
the `secure-node.nix` and `enable-tor.nix` presets enable.

A local user who takes BTCPay Server's port could show you a fake login page and collect
the admin password. So without `netns-isolation`, BTCPay Server listens on a unix socket,
and systemd holds `services.btcpayserver.address` and `port` with a socket unit,
`btcpayserver-proxy-*.socket`, also while BTCPay Server is stopped. The address must be a
numeric IP address without a zone ID, with or without `netns-isolation`. With a host name
or a zone ID, evaluation fails. The socket unit also takes the `Slice` and network
filters of `btcpayserver.service`. A switch that changes the address, port, slice or
network filters frees the port for a moment, so deploy such a change with
`nixos-rebuild boot` and reboot. In the tunnel, use the address and port that systemd
holds, as above, and not `localhost`.

BTCPay Server makes the first account that registers the server admin, which can use the
internal Lightning node. So when BTCPay Server has no admin, the unit `btcpayserver-admin`
creates the admin account `admin@localhost` before BTCPay Server accepts connections.
BTCPay Server then closes registration. Sign in with this account. The password is in
`$secretsDir/btcpayserver-admin-password`.
See: [Secrets dir](../configuration.md#secrets-dir)

An installation that already had an admin before bitcoinix 0.2.0 keeps it and gets no
`admin@localhost`. Sign in with your own account there.

You can change the account's email address and password in BTCPay Server. The secret file
keeps the first password.

## Check the admin accounts

Before bitcoinix 0.2.0, any local user could register first and become the admin until
you registered yours. So on an installation from before 0.2.0, check that each admin is
yours. Sign in, open Server Settings > Users and look at the users with the admin role.

If one isn't yours, or if you found registration closed before you registered, someone
else had admin access. An admin can install plugins that run as the `btcpayserver` user
and can use your Lightning node. So treat the node as compromised:

1. Stop BTCPay Server with `systemctl stop btcpayserver`.
2. Move the funds of the Lightning node and of the wallets on this node to a new wallet
   that this node doesn't control.
3. Set up the node again.

## Lightning backend

`services.btcpayserver.lightningBackend` connects BTCPay Server to the node's lnd or
Core Lightning. The two backends give BTCPay Server different access.

With `lnd`, BTCPay Server gets its own macaroon, `services.lnd.macaroons.btcpayserver`
(see [Custom macaroons](lnd.md#custom-macaroons)). It can read the node's state and create
invoices and addresses. It can't send funds or open or close channels, so BTCPay
Server can't make Lightning payouts.

With `clightning`, BTCPay Server has full control of the Lightning node, including its
funds. It joins the clightning group and uses lightningd's RPC socket `lightning-rpc`,
which allows every method. So BTCPay Server can pay invoices (`pay`, `xpay`), send
on-chain funds (`withdraw`), open and close channels (`fundchannel`, `close`) and start
plugins (`plugin`), which run as the clightning user. With clnrest enabled, the group
can also read clnrest's admin rune. A bug in BTCPay Server, a malicious BTCPay plugin or
a stolen admin session can drain the node. Since 2.5.0, BTCPay Server can also connect
through clnrest with a rune that allows only some methods, but bitcoinix doesn't set this
up yet. So BTCPay Server has no restricted access to Core Lightning.

The backend limits only what BTCPay Server can do with the Lightning node. A hot wallet
that you create in BTCPay Server keeps its keys on the node, so BTCPay Server can spend it
with either backend.

Use `lnd` when you want BTCPay Server limited, for example when its web interface is
reachable from the internet. bitcoinix turns on Core Lightning for BTCPay Server only
while it's the backend. So if your Core Lightning has channels, set
`services.clightning.enable = true` before you switch, or close the channels first.
Otherwise the switch stops Core Lightning, and nothing watches its channels. Both
daemons use port 9735 by default, so also give lnd another port, for example
`services.lnd.port = 9736;`.

## Restore BTCPay Server

On a fresh host, first [stage the backup and mask the services](restore.md).
Keep them masked until both databases and the data directories are ready.
Run the following as root in `bash -eo pipefail`.

NBXplorer holds hot wallet keys. The dumps create databases, so save
the empty ones first.
For `.sql.zstd` or `.sql`, use `zstd -dc` or `cat` in place of `gzip -dc`
and change the suffix. A retry preserves partial imports.

```bash
cd /root/restore
restore_psql() { runuser -u postgres -- psql -XAt -v ON_ERROR_STOP=1 -d postgres "$@"; }
for db in btcpaydb nbxplorer; do
  if [ -f "$db.done" ]; then continue; fi
  if [ "$(restore_psql -c "SELECT 1 FROM pg_database WHERE datname='$db'")" = 1 ]; then
    save=${db}_empty
    if [ "$(restore_psql -c "SELECT 1 FROM pg_database WHERE datname='$save'")" = 1 ]; then
      save=${db}_partial_$(date +%s)
    fi
    restore_psql -c "ALTER DATABASE $db RENAME TO $save"
  fi
  gzip -dc "backup/var/backup/postgresql/$db.sql.gz" | restore_psql >/dev/null
  touch "$db.done"
done
if [ ! -f files.done ]; then
  for user in btcpayserver nbxplorer; do
    cp -a "backup/var/lib/$user/." "/var/lib/$user/"
    chown -hR "$user:$user" "/var/lib/$user"
  done
  touch files.done
fi
cd /root
rm -f /run/systemd/system.control/{nbxplorer,btcpayserver,btcpayserver-admin}.service
systemctl daemon-reload
systemctl start btcpayserver
```

Check stores and wallets. After verification, drop only the empty databases
created by this procedure. Inspect any `_partial_` copies before removing them.

```bash
for db in btcpaydb_empty nbxplorer_empty; do
  runuser -u postgres -- dropdb --if-exists "$db"
done
```
