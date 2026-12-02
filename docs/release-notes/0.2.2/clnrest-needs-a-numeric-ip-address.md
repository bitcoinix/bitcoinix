#### clnrest needs a numeric IP address

`services.clightning.plugins.clnrest.address` must now be a numeric IP address without a
zone ID. With a host name like `localhost`, clnrest listened on the first address the name
resolved to, `::1`, but Tor forwarded clnrest's onion service to `127.0.0.1`. So the
lnconnect onion URL didn't reach clnrest, and another local user could listen on
`127.0.0.1` and get the rune from wallets that connect. See
[Upgrading to config version 0.2.2](../../upgrading/0.2.2/clnrest-needs-a-numeric-ip-address.md).

`services.rtl.address`, `services.btcpayserver.address` and `services.orchard.address`
now take only a numeric IP address, also with netns-isolation. A host name fails
evaluation with an error that names the option.
