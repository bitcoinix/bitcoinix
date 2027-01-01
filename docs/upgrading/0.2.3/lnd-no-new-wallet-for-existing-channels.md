#### lnd needs its wallet or seed when channel data exists

lnd no longer starts when its data dir (`/var/lib/lnd` by default) has a `channel.db`,
`channel.sqlite` or `channel.backup`, but neither `wallet.db` nor `lnd-seed-mnemonic`. A
running node has its wallet, so it isn't affected. If lnd stops with this error:

1. If `chain/bitcoin/<network>/channel.backup` exists in the data dir, copy it to a safe
   place outside of it, because lnd can replace this file. Otherwise, find the
   `channel.backup` that belongs to these channels in your backups.
2. Restore the seed that belongs to these channels to `lnd-seed-mnemonic`, and recover the
   channels as described in
   [Lightning channel databases](../../service/backups.md#lightning-channel-databases).
   Never restore a copied channel database.

To start with a new wallet instead, move the old data dir away and keep it.
