#### Backups fail when a backed-up path is a symlink

`services.backups` now fails before the backup starts when a path it includes,
a staged backup directory, the directory of the bitcoind wallet copies, a
database dump, or `services.duplicity.root` is a symlink or has a symlink in
its path. Only paths inside `services.duplicity.root` are checked. Before, the
backup reported success and left out the files behind the symlink. Set the
matching option to the real path. A symlink inside a data directory does not
fail the backup. See
[how to update a linked path](../../upgrading/0.2.3/backups-reject-linked-paths.md).
