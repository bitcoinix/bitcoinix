{ config, ... }:

{
  # With netns-isolation, BTCPay Server keeps listening on its namespace's address
  condition = config.services.btcpayserver.enable && !config.nix-bitcoin.netns-isolation.enable;
  message = ''
    systemd now holds `services.btcpayserver.address` and `port` with a socket unit,
    `btcpayserver-proxy-*.socket`. The address must be a numeric IP address without a
    zone ID. The first switch to this version frees the port for a moment. Deploy with
    `nixos-rebuild boot` and reboot. Use the held address in the SSH tunnel.
  '';
}
