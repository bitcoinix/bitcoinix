#### IPv6 addresses in service URLs

When a service listens on an IPv6 address, the URLs and endpoints that bitcoinix gives
other services to reach it now put the address in brackets. For example, with
`services.clightning.plugins.clnrest.address = "::1"`, RTL's backend URL is now
`https://[::1]:3010` instead of `https://::1:3010`. This applies to RTL, Unbeholden
LNURL's clnrest URL, mempool's nginx backend, BTCPay Server's NBXplorer and bitcoind
endpoints, bitcoind's I2P SAM address and the addresses that nodeinfo shows.
