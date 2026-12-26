#### No nightly database dumps without a backup

This applies if you use `services.backups` with `frequency = null` and with databases in
`services.backups.postgresqlDatabases`, which includes BTCPay Server's. These databases
were dumped to `/var/backup/postgresql` every night at 01:15. Now only a backup dumps
them, right before it copies them. To keep the nightly dump of a database, set for
example `systemd.timers.postgresqlBackup-nbxplorer.enable = true`, and don't run a
backup at the same time. A backup can leave out a database while it's being dumped.
