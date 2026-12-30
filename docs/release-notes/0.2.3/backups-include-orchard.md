#### Backups include Orchard's data

With Orchard, `services.backups` now also backs up a consistent copy of Orchard's
database and the key of its encrypted settings. Before, a restored Orchard
started without its accounts and settings. Backups made before this change contain them
only if you added the data dir to `services.backups.extraFiles`. Backups now leave out
the data dir even then. Restore both files from
`/var/lib/orchard-backup/current`. See [how to restore Orchard](../../service/backups.md#orchard).
