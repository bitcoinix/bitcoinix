{ config, ... }:

{
  condition = config.services.lnd.enable;
  message = ''
    lnd is updated to 0.22.0. Don't go back to lnd 0.21 once lnd 0.22 has started, also
    not by rolling back to an older system generation: you can lose incoming payments
    that are still settling.
    If you set `alias` in `services.lnd.extraConfig`, remove line breaks and invisible
    characters, such as those in some emoji, or lnd doesn't start. lnd also refuses to
    create or pay invoices whose description contains them.
    lnd no longer opens or accepts channels without anchor outputs, and ignores
    `protocol.no-anchors`. Scripts must use `sat_per_vbyte` instead of `sat_per_byte`.
  '';
}
