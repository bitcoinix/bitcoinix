# Backups

> The examples assume the `secure-node.nix` preset; see [Using services](../services.md).

`services.backups` backs up node data with duplicity, to `/var/lib/localBackups` by
default. See the Backups section in
[`examples/configuration.nix`](https://github.com/bitcoinix/bitcoinix/blob/master/examples/configuration.nix)
and the [module](https://github.com/bitcoinix/bitcoinix/blob/master/modules/backups.nix)
for the options.

The backup includes the data directories of bitcoind, lnd, Core Lightning, NBXplorer,
BTCPay Server, RTL and barkd, dumps of the BTCPay Server databases, `/var/lib/tor`,
`/var/lib/nixos` and, with `nix-bitcoin.generateSecrets`, the secrets directory.
RTL's data directory holds its 2FA secret. Instead of barkd's live wallet database and
mnemonic, the backup has a consistent copy of both; see [Bark](barkd.md#wallet-and-backups).
For Orchard, it has a copy of the database and settings key; see [Orchard](#orchard).
It leaves out the mainnet, signet and testnet4 blockchains and their indexes
unless `with-bulk-data` is set. This also covers networks previously used on the node.
With a narrower `services.duplicity.root`, the backup has only the parts of these paths
that are in the root. Evaluation warns about each of these paths that the root leaves out
in full or in part.

The backup fails before it starts if one of these paths, a staged backup directory,
a database dump, the directory of the bitcoind wallet copies, or
`services.duplicity.root`, is a symlink or has a symlink in its path. Only paths
inside `services.duplicity.root` are checked. duplicity would store the symlink and
leave out the files behind it. The error names the path. Set the matching option to
the real path, or replace the symlink with that path. A path that does not exist is
left out until a dump or snapshot creates it; the backup checks again before duplicity
starts. A symlink inside a data directory, such as a `blocks` directory on another
disk, does not fail the backup. The backup stores that symlink as a link. Paths in
`services.backups.extraFiles` are not checked.

## Lightning channel databases

The backup never includes lnd's `graph` directory, which holds `channel.db`, or
Core Lightning's `lightningd.sqlite3` in any network directory. It also excludes
the SQLite files set by `services.clightning.wallet` and each network's replica
at the configured replication destination. The daemons write these files while
the backup runs, so a copy can be torn. A copy is also outdated as soon as a channel changes.
A node that runs from an outdated channel database can broadcast a revoked channel
state, and the peer can then take all funds in that channel. Never restore a copied
channel database. Backups made before bitcoinix 0.2.0 contain them.

To recover Lightning funds, use these files from the backup instead. Both ways ask
each peer to force close its channel, so they need the peer to be reachable. They
get back settled funds, but not funds in pending payments.

- lnd: the seed `/var/lib/lnd/lnd-seed-mnemonic` and the static channel backup
  `/var/lib/lnd/chain/bitcoin/mainnet/channel.backup`.
  Restore the seed on a node where lnd hasn't created a wallet yet, and bitcoinix
  creates the wallet from it. Keep the restored `channel.backup` outside lnd's data
  directory, because lnd replaces its own copy with the channels it knows. Then run
  `lncli restorechanbackup --multi_file <path to channel.backup>`. See lnd's
  [recovery guide](https://github.com/lightningnetwork/lnd/blob/master/docs/recovery.md),
  also for recovering on-chain funds.
- Core Lightning: `hsm_secret` and `emergency.recover` in `/var/lib/clightning/bitcoin/`.
  Restore both to that directory, owned by the `clightning` user, before Core Lightning
  first starts on the node. Then run `lightning-cli emergencyrecover`. See Core
  Lightning's [recovery guide](https://docs.corelightning.org/docs/recovery).

For a copy of the Core Lightning database that's always current, use
[database replication](clightning.md#core-lightning-database-replication). When Core Lightning
stores its database in PostgreSQL, don't add it to
`services.backups.postgresqlDatabases`. Its dump is an outdated copy of the channel
state too. The same applies to lnd when it stores its databases in PostgreSQL, with
`db.backend=postgres` in `services.lnd.extraConfig`.

## bitcoind wallets

Before each backup, the `bitcoind-wallet-backup` unit asks bitcoind for a consistent
copy of each loaded wallet. It writes them to `/var/lib/bitcoind/wallet-backups`
as `wallet-<sha256 of the wallet name>.dat`, and `wallet-names.json` there maps each
file to its wallet name. bitcoinix manages this directory and replaces the copies
before each backup, so don't keep other files there. The backup also has the wallet
files themselves, but a copy of a loaded wallet's file can be torn. Restore a loaded
wallet from its copy, for example with `bitcoin-cli restorewallet <name> <copy>`.

When bitcoind doesn't run during a backup, there are no copies, and the wallet files
are consistent. If a copy fails, or bitcoind is starting or stopping, the `duplicity`
unit fails after the backup. With the `bitcoind-remote.nix` preset, the wallets are
on the other node, and the backup makes no copies.

## Cashu mint

When `cdk-mintd` is enabled, the backup briefly stops it to stage its complete data
and signing secrets in `/var/lib/cdk-mintd-backup/current`. A previously running
or starting mint is queued to restart before uploading; a stopped mint stays
stopped unless a new start is requested during staging. Duplicity includes
the snapshot and excludes live mint databases. A stop during staging cancels a
pending mint restart. Copy failures still back up the other services, then fail
the backup. See [mint backup and recovery](cdk-mint.md#automated-backups)
for the snapshot layout, custom secrets and the risks of restoring outdated spent-proof state.

## Orchard

Before each backup, `orchard-backup` stages a consistent copy of `orchard.db`
with `crypto.key` in `/var/lib/orchard-backup/current`. The key decrypts Orchard's
settings. The backup leaves out Orchard's data directory itself. The rest of it is
temporary, or Orchard generates it at startup. If a file is missing or the
copy fails, `duplicity` backs up the other files and then fails.

On a replacement node, start with the [mint recovery procedure](cdk-mint.md#restore-a-snapshot)
before the first deployment. Its step 1 also masks Orchard. Enable Orchard with the mint,
and restore it during step 5, while the backup masks are still in place.

Restore the staged files to a root-only directory, as root. Use your
`services.backups.destination` and the `backup-encryption-env` secret that belongs to it:

```bash
install -d -m 700 /root/orchard-restore
(
  set -a
  . /etc/nix-bitcoin-secrets/backup-encryption-env
  duplicity restore --path-to-restore var/lib/orchard-backup/current \
    file:///var/lib/localBackups /root/orchard-restore/snapshot
)
```

Then run this as root for the default Orchard user, group and data directory. Wait for
running backups to finish. Do not start backups or deploy during the restore.

```shell
(
  set -e
  snapshot=/root/orchard-restore/snapshot
  if [ -L "$snapshot" ]; then
    echo "Expected a directory at $snapshot" >&2
    exit 1
  fi
  for file in "$snapshot/orchard.db" "$snapshot/crypto.key"; do
    if [ -L "$file" ] || [ ! -f "$file" ] || [ ! -s "$file" ]; then
      echo "Expected a regular file at $file" >&2
      exit 1
    fi
  done

  if systemctl is-active --quiet duplicity.timer; then systemctl stop duplicity.timer; fi
  # A mint backup can restart Orchard. Block starts even if a job is queued.
  masks=/run/systemd/system.control
  install -d -m 755 "$masks"
  ln -sfn /dev/null "$masks/orchard.service"
  ln -sfn /dev/null "$masks/orchard-backup.service"
  systemctl daemon-reload
  systemctl stop orchard
  if [ "$(systemctl show -P ActiveState orchard-backup)" != inactive ]; then systemctl stop orchard-backup; fi

  cd /var/lib/orchard
  old=$(mktemp -d /root/orchard-old.XXXXXXXX)
  echo "Saving previous files in $old"
  # Start from an empty, private directory. An old journal would damage the restored database.
  install -d -o orchard -g orchard -m 700 .
  find . -mindepth 1 -maxdepth 1 -exec mv -t "$old" -- {} +
  install -o orchard -g orchard -m 600 "$snapshot/orchard.db" "$snapshot/crypto.key" .
  rm "$masks/orchard.service" "$masks/orchard-backup.service"
  systemctl daemon-reload
  systemctl start orchard
)
```

If the restore stops with an error, fix the cause and run it again. Orchard stays masked
until both files are restored. Each run saves the files that it replaces in a new directory.
Check Orchard before resuming mint recovery or restarting `duplicity.timer`.
