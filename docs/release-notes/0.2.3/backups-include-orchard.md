#### Backups include Orchard's data

With Orchard, `services.backups` now also backs up Orchard's data dir, with a consistent
copy of its database and the key of its encrypted settings. Before, a restored Orchard
started without its accounts and settings. Backups made before this change contain them
only if you added the data dir to `services.backups.extraFiles`. The live `orchard.db` is
now left out also then, and the backup has `orchard-backup.db` instead. See [how to restore Orchard](../../service/backups.md#orchard).
