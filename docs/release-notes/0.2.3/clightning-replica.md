#### Core Lightning protects the replica when the main database is missing or empty

With replication enabled, clightning stops before lightningd can overwrite a
nonempty replica with a newly created database. See
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/clightning-replica.md).
