{ config, lib, ... }:

let
  cfg = config.services.lnd;
  version = lib.getVersion cfg.package;
  # A nixpkgs whose Go is too old for lnd 0.22 keeps the older lnd. Show the notice
  # anyway, because no other one follows when lnd 0.22 arrives with a newer nixpkgs.
  keepsOldVersion = version != "" && lib.versionOlder version "0.22.0";
in {
  condition = cfg.enable;
  message = lib.optionalString keepsOldVersion ''
    Your configuration still uses lnd ${version}. The following applies as soon as it uses
    lnd 0.22, for example after you update nixpkgs.
  '' + ''
    lnd is updated to 0.22.0. Don't go back to lnd 0.21 once lnd 0.22 has started, also
    not by rolling back to an older system generation: you can lose incoming payments
    that are still settling.
    lnd now refuses to create invoices whose description contains line breaks or
    invisible characters, such as those in some emoji. It no longer opens or accepts
    channels without anchor outputs, and ignores `protocol.no-anchors`. Scripts must
    use `sat_per_vbyte` instead of `sat_per_byte`.
  '';
}
