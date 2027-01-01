{ config, ... }:

{
  condition = config.services.backups.enable;
  message = ''
    The backup now fails before it starts when a path it includes, a staged
    backup directory, the directory of the bitcoind wallet copies, a database
    dump, or `services.duplicity.root` is a symlink or has a symlink in its
    path. Only paths inside `services.duplicity.root` are checked. Before, the
    backup reported success and left out the files behind the symlink. Set the
    matching option to the real path, or replace the symlink with that path. A
    symlink inside a data directory does not fail the backup. See
    docs/service/backups.md.
  '';
}
