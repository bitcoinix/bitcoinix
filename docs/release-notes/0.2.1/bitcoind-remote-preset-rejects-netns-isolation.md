#### bitcoind-remote preset rejects netns-isolation

The `bitcoind-remote.nix` preset now fails evaluation together with
`nix-bitcoin.netns-isolation.enable`. The docs already said that the two don't work
together.
