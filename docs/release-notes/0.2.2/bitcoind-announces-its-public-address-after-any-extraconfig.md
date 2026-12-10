#### bitcoind announces its public address after any `extraConfig`

bitcoinix adds bitcoind's public address (`externalip`, for example from
`nix-bitcoin.onionServices.bitcoind.public`) and the credentials of the RPC users to
`bitcoin.conf` after `services.bitcoind.extraConfig`. If `extraConfig` ended in the section
of another network, like `[main]` on regtest, bitcoind ignored these settings, so it didn't
announce the address. They are now always in the section of the selected network.
