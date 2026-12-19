{ config, ... }:

let
  inherit (config.services) clightning;
in {
  condition = clightning.enable && clightning.plugins.clnrest.enable;
  message = ''
    Core Lightning is updated to 26.12.1. clnrest's websocket notification stream
    now needs a rune that allows the method `clnrest-notifications`, previously
    `listclnrest-notifications`, and refuses `readonly` runes. Create new runes for
    your own websocket clients. RTL needs no changes: its next start replaces its rune.
  '';
}
