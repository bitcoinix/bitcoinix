#### Core Lightning with a missing main database

With `services.clightning.replication.enable`, clightning now refuses to start when
the main database is missing or empty and there is a replica, or the replica can't be
read or isn't mounted. This also applies
after restoring a backup made by `services.backups`, which excludes the database.
[Restore from the current replica](../../service/clightning.md#restore-from-a-replica)
before starting clightning. The same section says how to
start a new node instead. A node with its current main database starts as before.
