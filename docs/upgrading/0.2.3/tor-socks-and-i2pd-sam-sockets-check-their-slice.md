#### Tor's SOCKS and i2pd's SAM sockets check their slice

The build fails if the `Slice` of Tor's SOCKS socket unit or i2pd's SAM socket unit is
not unset (or `[]`) or a single plain, well-formed slice name (also as a one-element
list), or if `BindNetworkInterface` is set (anything other than missing, `""` or
`[ "" ]`, such as `[ "eth0" "" ]`) on that slice (`system.slice` when unset), its dash-prefix drop-ins or
any of its parent slices up to `-.slice` in `systemd.slices`. That binds the held socket
to one interface and breaks reaching the port on the other interfaces (loopback
included). Move the service to another slice, set `BindNetworkInterface = ""` on that
slice, or opt out of the held socket.

As for the dashboard proxy sockets in
[Dashboard proxy sockets copy the dashboard's slice and network filters](dashboard-proxy-sockets-copy-slice-and-network-filters.md),
`SocketBindAllow`, `SocketBindDeny` and `BPFProgram` hooks other than `ingress` and
`egress` stay with the daemons. The build fails if the socket's slice, its dash-prefix
drop-ins or a parent slice has a bind policy, because it can block the socket unit's own
bind and leave the port unheld. bitcoinix refuses each `SocketBindDeny` entry after the
last `""`, also one for another address family, protocol or port, or one that a
`SocketBindAllow` entry covers, and each `BPFProgram` hook that runs when a socket is
created, configured or bound, like `bind4`, `post_bind4`, `sock_create` or `setsockopt`.
Put the bind policy on the service instead. The socket unit counts toward the
`ConcurrencyHardMax` and `ConcurrencySoftMax` of these slices, so they must leave room
for it. Otherwise its start can fail or wait and leave the port unheld. With `NFTSet`,
they start after `nftables.service` only when `networking.nftables.enable` is true, and
a unit that creates the sets must run in early boot. The copied BPF programs and the
interfaces in `RestrictNetworkInterfaces` must exist when the system reaches
`sysinit.target`.

If `tor.service` or `i2pd.service` sets `BPFProgram` without `ingress` or `egress`
entries, its socket unit no longer copies the empty list and gets a new unit name. A
`nixos-rebuild switch` to this version frees the port for a moment, so deploy it with
`nixos-rebuild boot` and reboot.
