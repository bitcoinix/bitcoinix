#### Wallet services wait for their data disks

This applies if `lnd`, `clightning` or `barkd` stores its wallet or channel database on
a separate disk or share. Deploying restarts these services, and systemd mounts a
missing disk before it starts them. If a service now runs from the directory below the
mount point, for example because a `nofail` disk failed at boot, it would then use the
wallet and channel state on the disk, or create a new wallet there. An older channel
state can lose the funds in the channels.

Before you deploy, run these checks on the node as root for each such service, while
it's running:

1. `findmnt --mountpoint <mount point>` must show the right disk, for every disk or
   share that holds a part of the data directory.
2. The service must use the databases on the disk. If the disk was mounted after
   the service started, the service still uses the files below the mount point,
   although `findmnt` shows the disk. For `lnd` on mainnet:

   ```
   pid=$(systemctl show -p MainPID --value lnd)
   for db in graph/mainnet/channel.db chain/bitcoin/mainnet/wallet.db; do
     find -L "/proc/$pid/fd" -mindepth 1 -maxdepth 1 -samefile "/var/lib/lnd/$db" -printf "$db is open\n"
   done
   ```

   This must print a line for both databases. For `clightning`, check
   `/var/lib/clightning/bitcoin/lightningd.sqlite3`, or your own path in
   `services.clightning.wallet`. `barkd` doesn't keep its database open. For `barkd`,
   these two lines must be the same:

   ```
   pid=$(systemctl show -p MainPID --value barkd)
   stat -L -c %d:%i "/proc/$pid/root/var/lib/barkd" /var/lib/barkd
   ```

If both are true, you can deploy. If not, wallet data may exist both on the disk and
below the mount point, and both can hold funds. Don't deploy or reboot yet:

1. Mask the service, so that nothing starts it again, and stop it. Set `service` to
   the affected service:

   ```
   service=lnd
   install -d -m 0755 /run/systemd/system.control
   ln -s /dev/null "/run/systemd/system.control/$service.service"
   systemctl daemon-reload
   systemctl stop "$service"
   systemctl show -p LoadState,ActiveState "$service"
   ```

   It must show `LoadState=masked`, and `inactive` or `failed`. The mask lasts until you reboot.
2. Unmount the disk if it's mounted, because it hides the files below the mount point.
   Move those files to another place, so that no older configuration can use them
   again. Then mount the disk and copy its files too.
3. Find out which copy has the wallet and the current channel state. Never merge the
   two copies. If they are different wallets, keep both. If you can't tell which channel
   state is current, start neither and don't deploy. See
   [backups](../../service/backups.md) for how to recover the funds.
4. Remove the old files from the disk, and put the current copy there with the same
   owner and modes. Remove the mask, run `systemctl daemon-reload`, and deploy.

Stopping or restarting a mount through systemd now also stops or restarts the wallet
service. Only mounts declared in `fileSystems` or `systemd.mounts` trigger the upgrade
notice. See [wallet data directories on separate
mounts](../../configuration.md#wallet-data-directories-on-separate-mounts).
