{ config, ... }:

let
  inherit (config.services) clightning;
in
{
  condition = clightning.enable && clightning.replication.enable;
  message = ''
    clightning now refuses to start if the main database is missing or empty and
    the replica isn't. Before, lightningd overwrote the replica. Restore
    the current replica as user `${clightning.user}` (see docs/service/clightning.md)
    or move it and its journals aside before starting a new node.
  '';
}
