#### Backups no longer dump the databases on a second timer

With `services.backups`, the databases in `services.backups.postgresqlDatabases`, such
as those of BTCPay Server, were also dumped by a separate timer at 01:15. A backup that
ran at that time could leave out a database without an error, including the one with the
keys of BTCPay Server's hot wallets. The timer also ran with
`services.backups.frequency = null`. Now only a backup dumps these databases, right
before it copies them. See
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/backups-no-separate-database-dumps.md)
if you want to keep the nightly dumps.
