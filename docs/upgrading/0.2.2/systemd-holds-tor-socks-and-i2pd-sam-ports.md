#### systemd holds Tor's SOCKS port and i2pd's SAM port while they restart

systemd now holds `services.tor.client.socksListenAddress` with a socket unit,
`tor-socks-proxy-*.socket`, and relays connections to Tor's Unix socket
`/run/tor-socks/socks` through `tor-socks-proxy.service`. All bitcoinix services keep
their existing SOCKS address and port (`127.0.0.1:9050`, or `169.254.<addressblock>.10:9050`
with netns-isolation).

`services.tor.client.socksListenAddress.addr` must be a numeric IP address without a
zone ID, and `port` must be a fixed non-zero port (not `0` or `"auto"`). Write a bare
port as `{ port = 9050; }`. Tor no longer sees the client's address, so
`IsolateClientAddr` doesn't separate clients. The build checks the torrc that NixOS
generates and fails for each line that Tor reads as `SocksPolicy`, in any spelling, also
when a newline in a setting adds it. A `%include` fails too, because bitcoinix can't
check the included files for a policy. With netns-isolation, each service had its own
address. Now services that send no SOCKS credentials, like lnd, Core Lightning and BTCPay
Server, can share circuits to the same destination address. bitcoind still gets its own
circuits. `IsolateDestAddr` stays enabled by default. To opt out and let Tor bind TCP
directly, set `services.tor.client.socksListenAddress.unix = null;`. Any other `unix`
value fails the build, because Tor would then bind no TCP port. A path literal fails too,
because tor.nix would copy it to the store.

When i2pd's SAM bridge is enabled (for example via `services.bitcoind.i2p`), systemd
holds `services.i2pd.settings.sam.address` and `port` with `i2pd-sam-*.socket`, and
passes the socket to a patched i2pd. i2pd still binds the SAM UDP port itself, because
other users could share a UDP port that systemd holds. `sam.enabled` must be `true` or
`false`, `sam.address` must be a numeric IP address without brackets or a zone ID, and
`sam.port` must be from 1 to 65535. A connection to the SAM port starts a stopped i2pd,
so to keep i2pd off, disable it in your configuration. Don't stop `i2pd-sam-*.socket`
while bitcoind runs: that frees the port, and bitcoind sends its I2P key to whoever
listens there. If you set `services.i2pd.package`, it must include
`pkgs/i2pd/sam-socket-activation.patch`, or i2pd runs without SAM.

Both socket units get the `IPAddressAllow` and `IPAddressDeny` settings of `tor.service`
and `i2pd.service`, which applied to the daemons' own listeners before.

Deploy this version with `nixos-rebuild boot` and reboot. A `nixos-rebuild switch`
frees Tor's port for a moment, and it can't start `i2pd-sam-*.socket` while the old
i2pd runs. The same applies to a later switch that changes an address or port. A
change to `net.ipv6.bindv6only` also applies to the SAM socket only after a reboot,
because the kernel reads it when systemd creates the socket. After the reboot, check
that the socket units are active:

```shell
systemctl list-units --all 'tor-socks-proxy-*.socket' 'i2pd-sam-*.socket'
```
