#### Backups fail when a backed-up path is a symlink

The backup now fails before it starts when a data directory, the secrets
directory, a staged backup directory, the directory of the bitcoind wallet
copies, a database dump, or `services.duplicity.root` is a symlink or has a
symlink in its path. Only paths inside `services.duplicity.root` are checked.
The error names the path. Before, the backup reported success and left out the
files behind the symlink.

If a backup fails with that error, set the matching option to the real path.
For a data directory on another disk, set the service's `dataDir` option to
that directory. For the secrets directory, set `nix-bitcoin.secretsDir`. Then
deploy, and run the backup again. A symlink inside a data directory, such as a
`blocks` directory on another disk, does not fail the backup. See
[Backups](../../service/backups.md).
