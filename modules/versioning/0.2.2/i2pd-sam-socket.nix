{ config, ... }:

{
  condition = config.services.i2pd.enable
    && (config.services.i2pd.settings.sam.enabled or false) == true;
  message = ''
    systemd now holds `services.i2pd.settings.sam.address` and `port` with a
    socket unit (`i2pd-sam-*.socket`), and bitcoinix patches i2pd to adopt
    that socket. `sam.address` must be a numeric IP address without brackets
    or a zone ID, and `sam.port` must be from 1 to 65535. A custom
    `services.i2pd.package` needs the same patch. A switch can't start the
    socket while the old i2pd runs, and bitcoind, which binds to the socket,
    then stays stopped. Deploy with `nixos-rebuild boot` and reboot.
  '';
}
