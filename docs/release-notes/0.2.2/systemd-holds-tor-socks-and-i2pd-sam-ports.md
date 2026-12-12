#### systemd holds Tor's SOCKS port and i2pd's SAM port while they restart

Any local user in the host network namespace could bind Tor's SOCKS port or i2pd's SAM
port while Tor or i2pd was stopped or restarting, also with netns-isolation, because
both daemons run in the host namespace on `nb-br`.

Now systemd holds `services.tor.client.socksListenAddress` from boot with a socket unit,
`tor-socks-proxy-*.socket`, and `tor-socks-proxy` relays each connection to Tor's Unix
socket in `/run/tor-socks`, which only user `tor` can enter. Tor no longer sees the
client's address, so with netns-isolation, services that send no SOCKS credentials,
like lnd and Core Lightning, can share circuits to the same destination address
(`IsolateDestAddr` stays active).

For i2pd, systemd holds `services.i2pd.settings.sam.address` and `port` with
`i2pd-sam-*.socket`, and bitcoinix patches i2pd to adopt the inherited socket. Without
bitcoinix's binary cache, enabling i2pd builds it from source. With
`services.i2pd.enable = lib.mkForce false`, bitcoinix holds no SAM port, and bitcoind
connects to `services.i2pd.settings.sam` as before, for example a SAM bridge on another
host.

Services that connect to either port bind to its socket unit. They stop when the socket
stops and don't start while it can't, so they never connect to a free port that another
local user could take. A service whose SOCKS proxy is clearly another endpoint doesn't
bind. Both socket units also get the slice and the network filters of `tor.service` and
`i2pd.service`. With `PrivateNetwork`, `NetworkNamespacePath`, `BindNetworkInterface` or
`BindToDevice` on `tor.service`, set `services.tor.client.socksListenAddress.unix = null;`,
so that Tor binds its port in its namespace itself. i2pd with SAM must run without these
settings. bitcoinix reads only one plain value of each and refuses other spellings.

Both addresses must be numeric IP addresses without a zone ID and fixed non-zero ports.
Deploy this version with `nixos-rebuild boot` and a reboot, and later changes to these
addresses or to the slice or network filters of the daemons too. See
[Upgrading to config version 0.2.2](../../upgrading/0.2.2/systemd-holds-tor-socks-and-i2pd-sam-ports.md).
