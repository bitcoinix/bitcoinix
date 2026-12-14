#### Tor's SOCKS and i2pd's SAM sockets check their slice

The socket units that hold Tor's SOCKS port and i2pd's SAM port now fail evaluation, like
the dashboard proxy sockets, when their `Slice` isn't unset or one plain slice name, or
when `BindNetworkInterface`, `SocketBindDeny` or a `BPFProgram` hook that runs when a
socket is created, configured or bound is set on that slice, its dash-prefix drop-ins or
a parent slice in `systemd.slices`. They also no longer copy a `BPFProgram` without
`ingress` or `egress` entries, which renames them once when `tor.service` or
`i2pd.service` sets one.
See
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/tor-socks-and-i2pd-sam-sockets-check-their-slice.md).
