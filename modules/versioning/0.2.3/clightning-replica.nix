{ config, ... }:

let
  inherit (config.services) clightning;
in
{
  condition = clightning.enable && clightning.replication.enable;
  message = ''
    clightning now refuses to start if the main database is missing or empty and there
    is a replica, or the replica can't be read or isn't mounted. Before, lightningd
    overwrote the replica. "Restore from a replica" in docs/service/clightning.md says
    how to restore it, and how to start a new node instead.
  '';
}
