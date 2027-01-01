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

With `clightning`, BTCPay Server connects to Core Lightning through clnrest, which
bitcoinix enables for it. BTCPay Server gets its own rune, which allows only the methods
that BTCPay Server calls: `getinfo`, `invoice`, `listinvoices`, `delinvoice`,
`waitanyinvoice`, `listpays`, `xpay`, `xkeysend`, `newaddr`, `listfunds`,
`listpeerchannels`, `listchannels`, `connect` and `fundchannel`. So BTCPay Server can pay
invoices, make Lightning payouts and open channels. It can't withdraw on-chain funds
(`withdraw`), close channels (`close`), start plugins (`plugin`) or create runes. Still, a
bug in BTCPay Server, a malicious BTCPay plugin or a stolen admin session can pay out the
node's Lightning funds. The rune limits methods, not their parameters. So BTCPay Server
can also open a channel to any peer with the node's on-chain funds and give them to that
peer (`fundchannel` with `push_msat` or `close_to`), read every invoice and payment on the
node (`listinvoices`, `listpays`), delete any invoice (`delinvoice`) and make lightningd
connect to any address (`connect`).

bitcoinix creates the rune once and keeps it at `btcpayserver-rune` in clightning's
network dir. The rune has the comment `bitcoinix-btcpayserver`. Each start of BTCPay
Server copies the rune to `clightning-rune` in its data dir and revokes all other runes
with this comment. BTCPay Server pins clnrest's certificate, `server.pem` in clnrest's
cert dir. When Core Lightning starts with another certificate, it restarts BTCPay Server.

The script gives everything that it runs as Core Lightning's user 60 seconds in total.
If it can't read the stored rune, it stops before revoking any runes.
When the copying fails, BTCPay Server starts with the copies that it has and logs the
error. The rune is copied first, so a failure can leave a new rune with the old
certificate. While a copy is missing, empty, unreadable or invalid, for example on its
first start while Core Lightning is down, BTCPay Server starts without its Lightning node,
and Core Lightning's next start restarts it. That start also restarts BTCPay Server when
its rune copy differs from the stored rune. When the copying fails while Core Lightning
runs, fix the cause and run `systemctl restart btcpayserver`. Until then, BTCPay Server
can keep using a valid copy, keep a revoked rune or run without its Lightning node.

To revoke the rune, for example after a leak, run `lightning-cli blacklistrune <id> <id>`
with the `unique_id` that `lightning-cli showrunes` shows for it. Then, while Core
Lightning runs, run `systemctl restart btcpayserver`, which creates a new rune. Check
`journalctl -u btcpayserver` for errors of the rune script. When you switch BTCPay Server
to `lnd`, the rune stays valid. So blacklist it before the deploy, while Core Lightning
still runs. RTL's runes work the same way, see
[Backend credentials](rtl.md#backend-credentials) for how Core Lightning numbers runes.

The backend limits only what BTCPay Server can do with the Lightning node. A hot wallet
that you create in BTCPay Server keeps its keys on the node, so BTCPay Server can spend it
with either backend.

Core Lightning's user and group can use lightningd's RPC socket, which allows every
method. So while Core Lightning is enabled, also with `lnd`, evaluation fails when BTCPay
Server's units run as that user or in that group. The check matches names, so it doesn't
check numeric IDs in the units' `User`, `Group` and `SupplementaryGroups`.

Use `lnd` when BTCPay Server must not send funds, for example when its web interface is
reachable from the internet. bitcoinix turns on Core Lightning for BTCPay Server only
while it's the backend. So if your Core Lightning has channels, set
`services.clightning.enable = true` before you switch, or close the channels first.
Otherwise the switch stops Core Lightning, and nothing watches its channels. Both
daemons use port 9735 by default, so also give lnd another port, for example
`services.lnd.port = 9736;`.
