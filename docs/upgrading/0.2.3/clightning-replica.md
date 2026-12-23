#### Core Lightning with a missing main database

With `services.clightning.replication.enable`, clightning now refuses to start
when the main database is missing or empty and the replica isn't. This also applies
after restoring a backup made by `services.backups`, which excludes the database.
[Restore from the current replica](../../service/clightning.md#restore-from-a-replica)
before starting clightning. To start a new node, move the replica and its journals
aside first. A node with its current main database starts as before.
