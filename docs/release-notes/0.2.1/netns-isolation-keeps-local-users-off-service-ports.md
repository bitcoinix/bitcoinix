#### netns-isolation keeps other local users off service ports

Without netns-isolation, clnrest, electrs and Fulcrum listen on the host's loopback
address. While one of them is down, for example during a restart or an update, another
local user can listen on its port and receive the clnrest rune from ZEUS or a wallet's
addresses through the onion service. The docs now explain this on the
[ZEUS](../../service/zeus.md#additional-lndconnect-features) and
[electrs and Fulcrum](../../service/electrs.md) pages and under
[network namespace isolation](../../configuration.md#network-namespace-isolation), which
prevents it. lnd's onion service forwards to a Unix socket and isn't affected. The
WireGuard preset and direct REST connections can't use netns-isolation, so the ZEUS page
recommends not to give untrusted users an account on such a node.
