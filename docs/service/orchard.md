# Orchard

[Orchard](https://orchard.space) provides a web dashboard for the local
[CDK Cashu mint](cdk-mint.md): balances, quotes, proofs, keysets and mint management.

```nix
services.orchard.enable = true;
```

This also enables `services.cdk-mintd` and its selected Lightning backend. Configure
the mint through `services.cdk-mintd`; for example, set `backend = "clightning";`
to use Core Lightning instead of LND. Orchard's Bitcoin, Lightning, Taproot Assets
and Prometheus panels are not configured by this module.

## Access and initial setup

The web interface listens on `127.0.0.1:3321` by default. For an SSH tunnel:

```bash
ssh -L 3321:127.0.0.1:3321 operator@node
```

Open `http://localhost:3321`. With network namespace isolation, use the Orchard
address from `nodeinfo` as the tunnel destination instead of `127.0.0.1`.
Alternatively, enable its onion service:

```nix
nix-bitcoin.onionServices.orchard.enable = true;
```

Use `nodeinfo` to find the onion address and open it in Tor Browser. The onion
service exposes port 80. For a public domain, put an HTTPS reverse proxy in front
of Orchard; the module does not open firewall ports.

Retrieve the setup key on the node (adjust the path if you changed
`nix-bitcoin.secretsDir` or `services.orchard.setupKeyFile`):

```bash
sudo cat /etc/nix-bitcoin-secrets/orchard-setup-key
```

Use this key to create the first administrator account, choosing your own username
and password. The setup key is not the login password. It is generated when
`nix-bitcoin.generateSecrets` is enabled; `services.orchard.setupKeyFile`
can instead point to an existing secret. Subsequent logins use the account you
created. Restarting Orchard invalidates login sessions.

While Orchard has no account, the setup key lets anyone who reaches the web interface,
also every local user, create the first administrator account. So a custom
`setupKeyFile` must be the path of a runtime file, as a string, that only the `orchard`
user can read. Evaluation fails for a path in the world-readable Nix store, like
`"${./setup-key}"` or a path below a NixOS link like `/run/current-system`, and for a path
through an `environment.etc` entry, whatever its source. The module can't see a
store file that tmpfiles rules, activation scripts or hand-made symlinks put somewhere
else, so don't make the key file that way. A tmpfiles rule or an activation script that
holds the key in its text puts the key itself in the store. Keep the file out of
`nix-bitcoin.secretsDir`, where the secrets setup makes every file that bitcoinix doesn't
manage readable only by root, and out of dirs that the service's sandbox hides, like
`/home`, `/root`, `/run/user` and `/tmp`. Orchard reads the key at each start, and a file
that you install by hand in `/run` is gone after a reboot. So put it there only if a
secrets tool like agenix makes it at each boot. After you replace the key in the file
that `setupKeyFile` names, restart Orchard with `systemctl restart orchard`. If a secrets
tool makes the file, put the new key in the tool's source.

## Permissions and configuration

Orchard runs as a separate user. It can read the mint SQLite database and its
WAL files, but cannot write them or read the mint seed, BDK wallet or Lightning
credentials. The mint data filesystem must support POSIX ACLs.
The module replaces access ACLs on the mint directory and DB/WAL/SHM files,
granting access only to the file owner and the restricted Orchard group.
Custom access ACL entries on these paths are overwritten, so old masked entries
cannot regain read or write access.
Orchard reapplies its read access at each start; an ACL failure stops only
Orchard, leaving the mint running. While Orchard is enabled, tmpfiles sets the
mint directory's mode to `0700` only when creating it, preserving access until
it reapplies the same managed directory ACL. That ACL also restores the owner's
permissions and removes access for other users. Without Orchard, normal `0700`
enforcement applies on every run.
Without network namespace isolation, a systemd socket reserves the HTTP port
even while Orchard is stopped and proxies connections to its private Unix socket.
`services.orchard.address` must be a numeric IP address without a zone ID, with or
without network namespace isolation. With a host name, a zone ID or a socket path,
evaluation fails. The socket unit (`orchard-proxy-*.socket`) also takes the `Slice` and
network filters of `orchard.service`. A switch that changes the address, port, slice or
network filters frees the port for a moment, so deploy such a change with
`nixos-rebuild boot` and reboot.

Management operations use CDK's gRPC API with mutual TLS. The RPC
listener stays on loopback, or the mint's private namespace address, independently
of the public mint HTTP listener. Its default port is 8086; change
`services.orchard.mintRpcPort` if needed.

Treat Orchard administrator access as mint administration access: it allows
metadata and fee changes and keyset rotation. Overriding quote payment state is
disabled. Changes made through Orchard can be replaced when a changed Nix mint
configuration is applied. Keep intended persistent settings in
`services.cdk-mintd.settings`.

Without automatic secret generation, supply `orchard-setup-key` (unless using
`services.orchard.setupKeyFile`) through your [secrets setup](../configuration.md).
The mutual TLS certificates for the local management RPC are generated
ephemerally at runtime under `/run/orchard-rpc-tls`, so no manual TLS setup is
needed.

## Outgoing requests and AI

Orchard's server fetches mint icons and checks public URLs from the mint's info.
OpenRouter and Telegram also make external requests when enabled in Orchard's
settings. The `enable-tor` preset enables both `services.orchard.tor.proxy` and
`services.orchard.tor.enforce`, routing these requests through Tor and blocking
direct external connections. Local mint connections stay direct. Without the
preset, enable the Tor client and both options to get the same behavior. Enabling
only the onion service does not proxy outgoing requests; without `tor.proxy`,
they use clearnet unless blocked by `tor.enforce`.

With `tor.proxy`, public URL and TCP port checks also resolve hostnames through
Tor, even if the node has a local DNS resolver. A failed Tor lookup or connection
does not fall back to clearnet. Checks still reject private destinations, including
names that Tor resolves to private addresses. Loopback mint addresses such as
`127.0.0.2` stay direct; Tor SOCKS listeners on `[::1]` are supported too.
Public icon fetches also stay on the proxy, including URLs with `.local`, `.lan`,
`.internal` or dotless hostnames.

Public URL and TCP port checks also reject site-local (`fec0::/10`),
well-known NAT64 (`64:ff9b::/96`) and local-use translation (`64:ff9b:1::/48`)
IPv6 addresses, even without Tor. Unlike the well-known prefix, the
[local-use prefix](https://www.rfc-editor.org/rfc/rfc8215.html#section-5) permits
translation to private IPv4 destinations.

AI is off by default and the server enforces the switch. When enabled in Orchard's
settings, the web assistant, active scheduled agents and the Telegram conversation
agent can send conversation content and mint data obtained through tool calls to
the configured provider, such as OpenRouter. Scheduled agents can do this without
a browser open. Tor does not prevent that provider from receiving the data.

Turning AI off blocks new inference requests, scheduled runs, Telegram AI
conversations and further agent tool calls. A provider request already in flight
may finish; data already sent cannot be recalled. Agent configuration and schedules
are retained, so active schedules resume when AI is enabled again. Model lists and
provider connection checks remain available for configuration while AI is off.

## State and recovery

Orchard stores accounts, settings and `crypto.key` in
`services.orchard.dataDir` (default `/var/lib/orchard`). `services.backups`
stages `crypto.key` and a consistent copy of `orchard.db` together in
`/var/lib/orchard-backup/current`. See
[how to restore them](backups.md#orchard). To back up by hand instead, copy this
whole directory while `orchard.service` is stopped, together with
`orchard-setup-key` if you want to keep the initial setup secret. Restore the
directory with the configured Orchard user/group and mode `0700`.

Use the [CDK backup and recovery procedure](cdk-mint.md#automated-backups) for
mint state. Orchard's database download does not include the signing secrets or
initialization guard, and its database restore cannot write the protected mint
database. Orchard stops with the mint during its backups and restarts when the
mint starts again.

For startup or connection failures, check `journalctl -u orchard -u cdk-mintd`.
See the [options](../options.md) for paths, listeners and package overrides.
