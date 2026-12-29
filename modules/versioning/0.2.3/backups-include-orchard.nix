{ config, ... }:

{
  condition = config.services.backups.enable && config.services.orchard.enable;
  message = ''
    Backups now include Orchard's data. The new `orchard-backup` unit stages a copy
    of Orchard's `orchard.db` with its `crypto.key` before each backup. The backup
    has this copy in `/var/lib/orchard-backup/current` and leaves out Orchard's data
    dir, also when `services.backups.extraFiles` has it. So restore
    both files from there, see docs/service/backups.md. The `duplicity` unit now also
    fails when this copy fails or when one of the two files is missing, for example
    before Orchard has started for the first time.
  '';
}
