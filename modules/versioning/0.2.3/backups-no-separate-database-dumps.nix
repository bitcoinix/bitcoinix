{ config, lib, ... }:

let
  inherit (config.services) backups;
  # Databases whose dump timer the user didn't enable again
  databases = lib.filter (db: !config.systemd.timers."postgresqlBackup-${db}".enable) backups.postgresqlDatabases;
in {
  condition = backups.enable && backups.frequency == null && databases != [];
  message = ''
    These databases are no longer dumped to `${config.services.postgresqlBackup.location}` every night: ${lib.concatStringsSep ", " databases}.
    Now only a backup dumps them, and with `services.backups.frequency = null` you start
    each backup yourself. To keep the nightly dump of a database, set for example
    `systemd.timers.postgresqlBackup-${lib.head databases}.enable = true;`.
  '';
}
