# Lightning Terminal

> The examples assume the `secure-node.nix` preset; see [Using services](../services.md).

Lightning Terminal (`services.lightning-terminal`) runs `litd` in remote mode against
`services.lnd`. It serves the local HTTPS web UI, manages Lightning Node Connect (LNC)
sessions for `https://terminal.lightning.engineering/`, and runs integrated subservers.

## Web interface

Lightning Terminal listens for HTTPS on `127.0.0.1:8443` by default. Open an SSH tunnel,
then visit `https://localhost:8443` in your browser:

```shell
ssh -L 8443:127.0.0.1:8443 operator@bitcoin-node
```

With `netns-isolation`, use the address from
`nodeinfo | jq -r '.["lightning-terminal"].local_address'` instead, e.g.
`169.254.1.39:8443`.

With the `secure-node.nix` or `enable-tor.nix` preset, Lightning Terminal also has an
onion service on port 443. Open `https://<onion_address>` in Tor Browser, using the
address from `nodeinfo | jq -r '.["lightning-terminal"].onion_address'`.

The generated certificate is self-signed, so the browser asks you to accept it, both
through the SSH tunnel and in Tor Browser, which asks again in each new session. Accept it
only after you compare its fingerprint with `$secretsDir/lightning-terminal-cert`.

> [!WARNING]
> The SSH tunnel and the onion service forward to litd's port, by default
> `127.0.0.1:8443`. While litd is down, for example during a restart or an update, any
> other local user can listen on this port and show a fake login page that collects the
> UI password, which controls lnd. That user can't present litd's certificate, so the
> fingerprint check above shows the fake page. With [network namespace isolation](../configuration.md#network-namespace-isolation),
> litd listens on its namespace's address, which no other local user can take.

The UI password is in `$secretsDir/lightning-terminal-password`, and the TLS certificate
is in `$secretsDir/lightning-terminal-cert`.
See: [Secrets dir](../configuration.md#secrets-dir)

## Pair with terminal.lightning.engineering (Lightning Node Connect)

Create a pairing session with `litcli`:

```shell
litcli sessions add --label="web" --type=admin
```

Copy `pairing_secret_mnemonic` from the JSON output into
`https://terminal.lightning.engineering/`. List sessions with
`litcli sessions list all`, and revoke a session with
`litcli sessions revoke --localpubkey=<hex_local_public_key>` (`litcli sessions list all`
prints `local_public_key` in base64, which you can decode to hex with
`printf '%s' '<base64_local_public_key>' | base64 -d | od -An -tx1 | tr -d '[:space:]'`).

When `services.lightning-terminal.tor.proxy` is on (enabled by `enable-tor.nix` and
`secure-node.nix`), `litd` routes outgoing gRPC and HTTP connections (including LNC
mailbox sessions, Loop, Pool, and Autopilot) through Tor's HTTP CONNECT tunnel
(`services.lightning-terminal.torHttpTunnelPort`, default `9080`).

## Subservers, credentials, and backups

- `faraday.enable` is `true` by default. Set `faraday.connectBitcoin = true` when Faraday
  needs direct `bitcoind` transaction lookups. This enables `services.bitcoind.txindex`,
  which cannot be used with `bitcoind` pruning and triggers a transaction-index build when
  enabled on an existing node.
- `loop.enable`, `pool.enable`, `taproot-assets.enable`, and `autopilot.enable` are `false`
  by default. In remote LND mode, `taproot-assets` supports Taproot Asset wallets and
  on-chain transfers, while Taproot Asset Lightning channels require upstream integrated
  LND mode.
- Lightning Terminal uses a dedicated macaroon (`services.lnd.macaroons.lightning-terminal`)
  and enables `services.lnd.rpcMiddleware.enable`. Because `litd` needs wallet, channel,
  signer, and macaroon-baking permissions and intercepts LND RPCs through `rpcMiddleware`
  (which exposes callers' raw macaroons to the interceptor), treat `lightning-terminal`
  and its UI password as admin-equivalent for `services.lnd`. Disabling
  `services.lightning-terminal` deletes its macaroon root key on LND's next start. Also
  revoke any super macaroons that `litd` baked for LNC sessions or accounts
  (`lncli listmacaroonids`).
- When `services.backups.enable` is on, `lightning-terminal-backup.service` writes online
  SQLite snapshots (`litd.db`, `faraday.db`, `loop_sqlite.db`, `tapd.db`) to `db-backups/`
  inside `services.lightning-terminal.dataDir` before each `duplicity.service` run, while
  live database files and WAL/SHM sidecars are excluded. Pool's `pool.db` uses `bbolt`,
  which holds an exclusive lock while `litd` runs. If `pool.db` is locked during a backup,
  `duplicity.service` still archives the rest of the node and then reports
  `lightning-terminal-backup.service` in `failed-dumps`. To take a fresh `pool.db`
  snapshot, stop `charge-lnd.timer` first if `services.charge-lnd.enable` is on (because
  `charge-lnd.service` starts `lnd.service`), run `systemctl stop lnd.service` (which stops
  `lightning-terminal.service` and keeps `lnd` from restarting it), run
  `systemctl start duplicity.service`, and then start `lnd.service` (and `charge-lnd.timer`
  if used). To restore from a backup, keep `lnd.service` and
  `lightning-terminal.service` stopped, restore `services.lightning-terminal.dataDir` into
  an empty directory (or delete any existing `<path>-wal`, `<path>-shm`, and
  `<path>-journal` files first), and copy each snapshot from `db-backups/<path>` back to
  `<path>` as `services.lightning-terminal.user` (e.g.
  `runuser -u "$litUser" -- cp -f ...`, default user `lightning-terminal`)
  before starting `lnd.service`.
