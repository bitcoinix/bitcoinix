#### Backups with a narrower duplicity root

With a `services.duplicity.root` other than `/`, the backup failed when its file list
named a path outside the root, like the secrets dir or the database dumps in
`/var/backup/postgresql`. Now the file list leaves these paths out. Evaluation warns about
each path of the file list that the root leaves out in full or in part. With a root in a
Core Lightning network dir, the backup now also leaves out the channel database there.
A root that contains `..` now fails evaluation, because duplicity doesn't resolve `..`, so
the exclusions of the channel databases wouldn't match below it.
