#### lnd needs its wallet or seed when channel data exists

lnd no longer starts when its data dir (`/var/lib/lnd` by default) has a `channel.db`,
`channel.sqlite` or `channel.backup`, but neither `wallet.db` nor `lnd-seed-mnemonic`. A
running node has its wallet, so it isn't affected. If lnd stops with this error:

1. If `chain/bitcoin/<network>/channel.backup` exists in the data dir, copy it to a safe
   place outside of it, because lnd can replace this file. Otherwise, find the
   `channel.backup` that belongs to these channels in your backups.
2. Stop lnd, which otherwise keeps restarting and would create a new wallet. Move the old
   data dir away and keep it, so that lnd never runs from its channel database, which can
   be outdated. Then create an empty one:
   ```shell
   systemctl stop lnd &&
     mv -T /var/lib/lnd /var/lib/lnd.old &&
     systemd-tmpfiles --create --prefix=/var/lib/lnd
   ```
3. Copy the seed that belongs to these channels to the new data dir and start lnd, which
   creates the wallet from it:
   ```shell
   seed='<path to the seed>'
   install -o lnd -g lnd -m 400 "$seed" /var/lib/lnd/lnd-seed-mnemonic &&
     systemctl start lnd
   ```
4. Recover the channels from the saved `channel.backup` as described in
   [Lightning channel databases](../../service/backups.md#lightning-channel-databases).

To start with a new wallet instead, run `systemctl start lnd` after step 2.
