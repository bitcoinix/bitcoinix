{ config, lib, ... }:

let
  dashboards = lib.filter (name: config.services.${name}.enable) [ "rtl" "orchard" "btcpayserver" ];
  plural = lib.length dashboards > 1;
  join = items: if lib.length items < 2 then lib.concatStrings items
    else "${lib.concatStringsSep ", " (lib.init items)} and ${lib.last items}";
  names = join dashboards;
  units = join (map (name: "`${name}-proxy-*.socket`") dashboards);
in {
  condition = !config.nix-bitcoin.netns-isolation.enable && dashboards != [];
  message = if plural then ''
    The socket units ${units} now take the `Slice` and network filters
    of ${names} and hash them into their unit names. A `nixos-rebuild
    switch` to this version replaces them and frees their ports for a
    moment. Deploy with `nixos-rebuild boot` and reboot.
  '' else ''
    The socket unit ${units} now takes the `Slice` and network filters
    of ${names} and hashes them into its unit name. A `nixos-rebuild
    switch` to this version replaces it and frees the port for a moment.
    Deploy with `nixos-rebuild boot` and reboot.
  '';
}
