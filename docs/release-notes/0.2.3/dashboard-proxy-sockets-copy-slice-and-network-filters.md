#### Dashboard proxy sockets copy the dashboard's slice and network filters

Without netns-isolation, the socket units that hold the ports of RTL, Orchard and
BTCPay Server (`rtl-proxy-*.socket`, `orchard-proxy-*.socket` and
`btcpayserver-proxy-*.socket`) copied only `IPAddressAllow` and `IPAddressDeny`. They now
take the dashboard service's `Slice`, `IPIngressFilterPath`, `IPEgressFilterPath`,
`RestrictNetworkInterfaces`, `ingress` and `egress` `BPFProgram` entries and `NFTSet` as
well, and start after `nftables.service` when `NFTSet` is set and
`networking.nftables.enable` is true.

Each socket unit now hashes these settings into its unit name, so a switch replaces the
socket unit when they change. Without netns-isolation, this renames the socket units on
the upgrade to 0.2.3. Deploy this version, and later changes to a dashboard's slice or
network filters, with `nixos-rebuild boot` and a reboot. See
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/dashboard-proxy-sockets-copy-slice-and-network-filters.md).
