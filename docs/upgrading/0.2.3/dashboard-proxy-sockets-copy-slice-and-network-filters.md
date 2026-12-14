#### Dashboard proxy sockets copy the dashboard's slice and network filters

Without netns-isolation, the socket units that hold the HTTP ports of RTL, Orchard and
BTCPay Server (`rtl-proxy-*.socket`, `orchard-proxy-*.socket` and
`btcpayserver-proxy-*.socket`) now take `Slice`, `IPAddressAllow`, `IPAddressDeny`,
`IPIngressFilterPath`, `IPEgressFilterPath`, `RestrictNetworkInterfaces`, the `ingress`
and `egress` entries of `BPFProgram`, and `NFTSet` from `rtl.service`, `orchard.service`
and `btcpayserver.service`. `SocketBindAllow`, `SocketBindDeny` and other `BPFProgram`
hooks stay on the dashboard service as its own bind policy, because a deny rule or a
bind `BPFProgram` hook could block the socket unit's own bind and leave the port unheld.
systemd creates the listening socket in the dashboard's `Slice`, so evaluation fails if a
bind policy is set on that slice (`system.slice` when unset), its dash-prefix drop-ins or
any of its parent slices up to `-.slice` in `systemd.slices`. For simplicity, bitcoinix
refuses each `SocketBindDeny` entry after the last `""`, also one for another address
family, protocol or port, or one that a `SocketBindAllow` entry covers. It also refuses
`BPFProgram` hooks that run when a socket is created, configured or bound (`bind4`,
`bind6`, `post_bind4`, `post_bind6`, `sock_create`, `sock_ops`, `setsockopt`,
`getsockopt` and types it doesn't know), and accepts `ingress`, `egress`, `connect4`,
`connect6`, `sendmsg4`, `sendmsg6`, `recvmsg4`, `recvmsg6`, `sysctl` and `device`. Put
the bind policy on the dashboard service instead, or move the service to another slice.
The socket unit also counts toward the `ConcurrencyHardMax` and `ConcurrencySoftMax` of
these slices, so they must leave room for it. Otherwise its start can fail or wait and
leave the port unheld.

With `NFTSet` and `networking.nftables.enable`, the socket unit starts after
`nftables.service`. If another unit creates the sets, that unit must run in early boot
with `DefaultDependencies=no` and before `sockets.target`, like `nftables.service`, and
you must order the socket unit after it. Ordering the socket unit after an ordinary
service, which starts after `basic.target`, creates an ordering cycle at boot that
systemd may break by dropping the socket unit's start job and leaving the port unheld.
On a switch that creates or reinstalls nftables sets, or enables nftables, NixOS reloads
nftables after `systemctl daemon-reload`, which recreates the tables and leaves the held
port out of the sets until the next `systemctl daemon-reload` or reboot; run
`systemctl daemon-reload` after such a switch.

The pinned programs of `IPIngressFilterPath`, `IPEgressFilterPath`, and the copied
`ingress` and `egress` entries of `BPFProgram` must exist when the system reaches
`sysinit.target`, because the socket units start right after it. When systemd opens the
socket, it stops loading `IPIngressFilterPath` and `IPEgressFilterPath` at the first
program it cannot load: a missing ingress program skips all later ingress programs and
all egress programs, and a missing egress program skips all later egress programs. Only
a missing copied `BPFProgram` entry is skipped on its own.
`RestrictNetworkInterfaces` resolves interface names at the same point and skips names it
cannot resolve, so interfaces listed there must exist when the system reaches
`sysinit.target`. For an interface that appears later, such as a WireGuard interface,
filter addresses with `IPAddressAllow` and `IPAddressDeny` instead.

bitcoinix copies these settings line by line, so evaluation fails if they contain `%`
specifiers (which systemd would resolve for the socket unit, not the service),
backslashes or line breaks, or if a `BPFProgram` entry is not a plain `type:path`.
Without netns-isolation, evaluation also fails if `PrivateNetwork` or
`NetworkNamespacePath` gives the dashboard service or its socket unit a network
namespace of their own, or if `BindNetworkInterface` or `BindToDevice` binds their
sockets to one interface (which breaks reaching the port on the other interfaces,
loopback included); enable `nix-bitcoin.netns-isolation` instead. Evaluation also fails
if the socket's `Slice` is not unset (or `[]`) or a single plain, well-formed slice name (also as a
one-element list), or if
`BindNetworkInterface` is set (anything other than missing, `""` or `[ "" ]`, such as
`[ "eth0" "" ]`) on that slice (`system.slice` when unset), its dash-prefix drop-ins or
any of its parent slices up to `-.slice` in `systemd.slices`, because that binds the
held socket to one interface and
breaks reaching the port on the other interfaces (loopback included); move the dashboard
service to another slice, set `BindNetworkInterface = ""` on that slice, or enable
`nix-bitcoin.netns-isolation`.

Each socket unit now hashes these settings together with its address into its unit name,
so a `nixos-rebuild switch` replaces it when they change. Without netns-isolation,
upgrading to 0.2.3 renames the socket units of RTL, Orchard and BTCPay Server, and a
switch frees the port for a moment between stopping the old socket and starting the new
one. Deploy this version, and later changes to these settings, with `nixos-rebuild boot`
and reboot.
