#### systemd holds Tor's SOCKS port and i2pd's SAM port while they restart

systemd now holds `services.tor.client.socksListenAddress` with a socket unit,
`tor-socks-proxy-*.socket`, and relays connections to Tor's Unix socket
`/run/tor-socks/socks` through `tor-socks-proxy.service`. All bitcoinix services keep
their existing SOCKS address and port (`127.0.0.1:9050`, or `169.254.<addressblock>.10:9050`
with netns-isolation). systemd holds only `socksListenAddress`. Tor binds any other
`SOCKSPort` itself, so such a port is free while Tor restarts.

`services.tor.client.socksListenAddress.addr` must be a numeric IP address without a
zone ID, and `port` must be a fixed non-zero port (not `0` or `"auto"`). For an
IPv4-mapped address like `[::ffff:127.0.0.1]`, write `127.0.0.1`. A bare port
fails the build, so write it as `{ port = 9050; }`. Tor no longer sees the client's
address, so `IsolateClientAddr` doesn't separate clients. The build checks the torrc that NixOS
generates and fails for each line that Tor reads as `SocksPolicy`, in any spelling, also
when a newline in a setting adds it. A `%include` fails too, because bitcoinix can't
check the included files for a policy. The build also fails when no `SocksPort` listens on
the relay's socket, or when one binds the port that systemd holds, like a forced
`SOCKSPort` on `127.0.0.1:9050`. Without any `SocksPort`, Tor binds `127.0.0.1:9050`
too. A line that assigns a value to `SocksPortLines` also fails the build, because Tor
refuses it and doesn't start. With netns-isolation, each service had its own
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
so to keep i2pd off, disable it in your configuration. If you set `services.i2pd.package`,
it must include `pkgs/i2pd/sam-socket-activation.patch`, or i2pd runs without SAM.
With `services.i2pd.enable = lib.mkForce false`, bitcoinix holds no SAM port, and bitcoind
with `i2p` connects to `services.i2pd.settings.sam` as before, for example to a SAM bridge
on another host. Protect that endpoint yourself. An address on this host, like the default
`127.0.0.1`, is a free port that any local user can take while nothing listens on it.

The socket units open the ports in the host network namespace. With `PrivateNetwork`,
`NetworkNamespacePath`, `BindNetworkInterface` or `BindToDevice` on `tor.service`, the
build fails until you set `services.tor.client.socksListenAddress.unix = null;`. Tor then
binds its port in its namespace itself, as before. i2pd with SAM must run without these
settings, and the socket units must not use them either. bitcoinix reads only one plain
value of each, like `false` or `""`, and refuses other spellings. bitcoinix checks the
settings of `tor.service`, `i2pd.service` and the socket units themselves, not drop-ins
such as `tor-socks-proxy-.socket.d`. netns-isolation runs both daemons in the host
namespace, so they keep their socket units.

Services that connect to either port bind to its socket unit. For the SAM port, that's
bitcoind with `i2p`. For the SOCKS port, that's bitcoind, lnd, Core Lightning, Mempool
and unbeholden-lnurl with a SOCKS proxy that can be Tor's port, lnd, Orchard and barkd with
`tor.proxy`, Core Lightning when trustedcoin or CLBOSS uses the port, and BTCPay Server
always. They stop when the socket stops and don't start while it can't, so they never
connect to a free port that another local user could take. A proxy is another endpoint
only when it's a numeric address and port, like `127.0.0.1:19150` or
`socks5h://user:password@[::1]:9050`, with another port than Tor's, or with another
address when neither address is `0.0.0.0`, `::` or an IPv4-mapped or IPv4-compatible IPv6
address. Any other proxy, like `localhost:9050`, binds. systemd holds only Tor's own
address, so give clients that address and not a name, which can resolve to another
address too. bitcoind also binds to both sockets when a key in its `extraConfig` contains
`proxy`, `onion`, `i2psam`, `includeconf` or `settings`, also with a section or `no`
prefix like `main.proxy` or `noproxy`, because each can point it at either port. Comments
and values don't count.
After you stop a socket unit, start the socket and then these services again.

Both socket units get the `Slice`, `IPAddressAllow`, `IPAddressDeny`,
`IPIngressFilterPath`, `IPEgressFilterPath` and `RestrictNetworkInterfaces` settings of
`tor.service` and `i2pd.service`, their `ingress` and `egress` `BPFProgram`s and their
`NFTSet`s, which applied to the daemons' own listeners before. With `NFTSet`, the socket
units start after `nftables.service`. If another unit creates the sets, order the socket
units after it too. The pinned programs of `IPIngressFilterPath`, `IPEgressFilterPath`
and `BPFProgram` must exist when the system reaches `sysinit.target`, because the socket
units start right after it, and systemd skips a missing program when it opens the socket.
bitcoinix copies these settings line by line, so they must not use % specifiers, which
would resolve to the socket unit's name, backslashes or line breaks, and each
`BPFProgram` must be a plain `type:path`.
systemd creates the listening socket in the socket unit's own cgroup, so a custom slice
with IP filters must cover it too. `SocketBindAllow` and `SocketBindDeny` stay with the
daemons, because they would block the socket unit's own bind.

Deploy this version with `nixos-rebuild boot` and reboot. A `nixos-rebuild switch`
frees Tor's port for a moment, and it can't start `i2pd-sam-*.socket` while the old
i2pd runs. A service that binds to a socket unit that didn't start stays stopped until
the socket starts. A later change to an address or port, or to the `Slice` or network
filters of `tor.service` or `i2pd.service`, gives the socket unit a new name, so a switch
replaces it the same way. Deploy such a change with `nixos-rebuild boot` and reboot too.
With krops, `deploy` always switches. To deploy with `boot`, add `operation = "boot";` to
the `writeDeploy` arguments in `krops/deploy.nix`, deploy, and reboot the node. Then remove
the line again, so that later deployments switch.
A change to `net.ipv6.bindv6only` also applies to the SAM socket only after a reboot,
because the kernel reads it when systemd creates the socket. After the reboot, check
that the socket units are active:

```shell
systemctl list-units --all 'tor-socks-proxy-*.socket' 'i2pd-sam-*.socket'
```
