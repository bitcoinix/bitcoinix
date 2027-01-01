#### lnd doesn't create a new wallet next to existing channel data

When lnd's wallet and seed file are both missing, but its data dir still has a
`channel.db`, `channel.sqlite` or `channel.backup`, lnd now stops with an error that names
the file. Before, bitcoinix created a new seed and wallet, which can't use these files.
Without a wallet, lnd also stops when it can't access its network or graph dir, which could
hide these files. A new node and a node with a wallet or a seed file start as before. The
check can't see channels in a PostgreSQL database or a channel backup at a custom path. See the
[upgrade notes](../../upgrading/0.2.3/lnd-no-new-wallet-for-existing-channels.md).
