{ config, ... }:

{
  condition = config.services.tor.enable
    && config.services.tor.client.enable
    && (config.services.tor.client.socksListenAddress.unix or null) == "/run/tor-socks/socks";
  message = ''
    systemd now holds `services.tor.client.socksListenAddress` with a socket
    unit (`tor-socks-proxy-*.socket`) and relays connections to Tor's Unix
    socket `/run/tor-socks/socks`. `addr` must be a numeric IP address without
    a zone ID and `port` must be a fixed non-zero port. Tor no longer sees the
    client's address, so `IsolateClientAddr` doesn't separate clients, and the
    build fails for a torrc line that Tor reads as `SocksPolicy` or `%include`.
    With netns-isolation, services that send no SOCKS credentials, like lnd and
    Core Lightning, can share circuits to the same destination address
    (`IsolateDestAddr` stays active).
    The first switch to this version frees the port for a moment. Deploy with
    `nixos-rebuild boot` and reboot.
  '';
}
