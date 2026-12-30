# Restore a node

Use a fresh, private NixOS host, the same bitcoinix version and Bitcoin network,
and a successful [backup](backups.md). These examples use generated secrets,
local bitcoind and default paths. Keep the old node off. **Keep a separate
off-node copy of the original backup and password.** Block external access,
including reverse proxies. Run only the sections for services you used.

Run the commands as root in `bash -eo pipefail`. Stop on errors. Retry the
failed step in a fresh shell. Never overwrite a working wallet or database.

## Restore secrets and sync bitcoind

Install `duplicity` and `jq`. Copy the backup to `/var/lib/localBackups` and
its password to `/root/backup-encryption-password` (mode 0400). Stage the
archive privately. File owners can differ on the new host.

```bash
install -d -m 700 /root/restore
if [ ! -d /root/restore/backup ]; then
  tmp=$(mktemp -d /root/restore/unpack.XXXXXXXX)
  PASSPHRASE=$(cat /root/backup-encryption-password) \
    duplicity restore file:///var/lib/localBackups "$tmp/archive"
  mv -T "$tmp/archive" /root/restore/backup
fi
dir=/etc/nix-bitcoin-secrets
install -d -m 700 "$dir"
for file in /root/restore/backup"$dir"/*; do
  dest="$dir/${file##*/}"
  if [ -e "$dest" ]; then cmp "$file" "$dest"; fi
  install -p -m 400 "$file" "$dest"
done
```

Keep the timestamps (`-p`) so setup preserves the Bitcoin RPC credentials.
Check for missing secrets before deployment. bitcoinix can generate replacements.
Enable **only bitcoind** and its dependencies, with `nix-bitcoin.generateSecrets = true;`,
`services.bitcoind.prune = 0;` and wallet support.

If you use Tor, keep its client running for downloads and peer connections.
Use console access and add these overrides to **both** deployments. They
disable incoming onion services, including SSH in `secure-node`. Remove
any manual hidden service settings too.

```nix
services.tor.enable = true;
services.tor.client.enable = true;
nix-bitcoin.onionServices = lib.mkForce {};
services.tor.relay.onionServices = lib.mkForce {};
nix-bitcoin.onionAddresses.access = lib.mkForce {};
nix-bitcoin.onionAddresses.services = lib.mkForce [];
```

Make this the boot configuration with `nixos-rebuild switch`. Reboots are
safe during the download. Run this block only if you had [onion services](nodeinfo.md#troubleshoot-onion-addresses)
with default key paths. A new key gives a different address.
If a directory conflicts, keep the service disabled, move that directory
aside and retry with the original key.

```bash
for src in /root/restore/backup/var/lib/tor/onion/*; do
  test -s "$src/hs_ed25519_secret_key"
  dest=/var/lib/tor/onion/${src##*/}
  if [ -e "$dest" ]; then diff -qr "$src" "$dest"; else cp -a "$src" "$dest"; fi
  chown -hR tor:tor "$dest"
  find "$dest" -type d -exec chmod 700 {} +
  find "$dest" -type f -exec chmod 600 {} +
done
```

Check that every expected service has its original key. For `secretKey`,
restore the external key at its configured path instead.
Wait for `bitcoin-cli getblockchaininfo` to show `initialblockdownload: false`
and matching `blocks` and `headers`.

## Hold services

Immediately before the second deployment, run this block. **After a reboot,
run it again before anything else.** The masks disappear on reboot. Reapply
the temporary deployment, then resume at the first unfinished step. For services
already restored, remove only their masks and start them with their existing data.

```bash
masks=/run/systemd/system.control
install -d -m 755 "$masks"
for unit in duplicity cdk-mintd-backup cdk-mintd orchard orchard-backup \
            lnd clightning nbxplorer btcpayserver btcpayserver-admin \
            unbeholden-lnurl barkd barkd-backup rtl; do
  ln -sfn /dev/null "$masks/$unit.service"
done
ln -sfn /dev/null "$masks/duplicity.timer"
systemctl daemon-reload
```

For a mint, restore its initialization guard **before enabling it**.
Keep `allowNewMint` off. If the marker is missing, stop and check
[mint recovery](cdk-mint.md#restore-a-snapshot).

```bash
dir=/var/lib/nixos/cdk-mintd
install -d -m 755 "$dir"
if [ ! -e "$dir/initialized" ]; then
  install -m 600 /root/restore/backup"$dir/initialized" "$dir/"
fi
```

Deploy with `nixos-rebuild test` so a reboot returns to the first configuration.
Set `services.backups.enable = true;` and enable only services you will restore.
Keep your usual `services.backups.frequency` (`null` for manual backups).
Check `systemctl show -p LoadState` for each masked unit after deployment.

- Set `services.clightning.replication.enable = false;` before starting Core
  Lightning. A fresh database can overwrite a [live replica](clightning.md#restore-from-a-replica).
- Leave [RTL](rtl.md) disabled until you restore `/var/lib/rtl` (2FA) with
  the new owner. Leave other unlisted services disabled.
  Keep the old archive for any service left out of new backups.
- For [Bark](barkd.md#wallet-and-backups), set `services.barkd.createWallet = false;`.
  Follow its recovery steps. Remove the `barkd.service` mask and run
  `systemctl daemon-reload` just before its first instructed start.
- Keep [Unbeholden LNURL](unbeholden-lnurl.md) offline. A stale backup can
  reopen claimed vouchers and roll back payment IDs and budgets.

## Bitcoin wallets

List the loaded wallets with `cat /root/restore/backup/var/lib/bitcoind/wallet-backups/wallet-names.json`.
Run the block for each name in the values, replacing `savings`.
If the map is missing or lacks a name, stop and find a
[consistent copy](backups.md#bitcoind-wallets). Only if bitcoind was stopped
or that wallet was unloaded throughout the backup, replace the `copy=` and
`file=` lines with `file=/root/restore/backup/var/lib/bitcoind/wallets/savings/wallet.dat`
using the actual archived path.

```bash
name=savings
dir=/root/restore/backup/var/lib/bitcoind/wallet-backups
copy=$(jq -er --arg n "$name" 'to_entries[] | select(.value == $n) | .key' "$dir/wallet-names.json")
file="$dir/$copy"
dest=/var/lib/bitcoind/wallet-backups
install -d -o bitcoin -g bitcoin -m 700 "$dest"
install -o bitcoin -g bitcoin -m 600 "$file" "$dest/restore.dat"
if ! bitcoin-cli listwallets | jq -e --arg n "$name" 'index($n) != null'; then
  bitcoin-cli restorewallet "$name" "$dest/restore.dat" true
fi
rm -f "$dest/restore.dat"
```

## Lightning wallets

Never restore [channel databases](backups.md#lightning-channel-databases) from an archive.
Restore each wallet you used before importing its static channel backup.

- [lnd](lnd.md#restore-an-lnd-wallet) needs a recovery window on first unlock.
- For Core Lightning, prefer a [verified current replica](clightning.md#restore-from-a-replica).
  Otherwise [scan from before the first deposit](clightning.md#restore-a-core-lightning-wallet).

## Channel payouts

Only for channels still to recover. Check the expected IDs first. Skip a
daemon if it had no channels. After an interruption check pending closes
and recovered channels before repeating an import.

For lnd, check `lncli verifychanbackup --multi_file /var/lib/lnd-restore/channel.backup`.

```bash
if [ ! -f /root/restore/lnd-imported ]; then
  lncli restorechanbackup --multi_file /var/lib/lnd-restore/channel.backup
  touch /root/restore/lnd-imported
fi
```

For Core Lightning, **skip this if you restored a replica**. Otherwise check
`lightning-cli getemergencyrecoverdata`.

```bash
if [ ! -f /root/restore/cln-imported ]; then
  lightning-cli emergencyrecover
  touch /root/restore/cln-imported
fi
```

Peers must reconnect and force-close. Ask their operators if needed. Wait for
confirmations and sweeps. Check `lncli walletbalance` or `lightning-cli listfunds`.

## Applications

- [Restore BTCPay Server and NBXplorer](btcpayserver.md#restore-btcpay-server).
- [Restore Unbeholden LNURL](unbeholden-lnurl.md#restore-unbeholden-lnurl)
  and reconcile claims before starting it.

### Mint and Orchard

Follow [mint recovery](cdk-mint.md#restore-a-snapshot) from step 2 through
the [Orchard restore](backups.md#orchard) in step 5. Stop there. Keep the
backup masks and external access restrictions. Check keysets, quotes and
login. Reconcile spent proofs and liabilities since the snapshot.

## Finish

**Only after all data and services are restored and checked**, including
on nodes without a mint, start a new backup chain. Duplicity refuses to
extend another host's chain. Keep the original off the node. For the local
directory below, move the working copy aside once. For a mount or remote
destination, configure a new empty location instead.

```bash
if [ ! -e /var/lib/localBackups.original ]; then
  mv -T /var/lib/localBackups /var/lib/localBackups.original
fi
install -d -m 700 /var/lib/localBackups
rm -f /run/systemd/system.control/{duplicity,cdk-mintd-backup,orchard-backup,barkd-backup}.service
systemctl daemon-reload
systemctl start duplicity.service
```

After success, clear the remaining recovery masks, including skipped services.
The timer runs only with a configured schedule.

```bash
masks=/run/systemd/system.control
rm -f "$masks"/{cdk-mintd,orchard,lnd,clightning,nbxplorer,btcpayserver,btcpayserver-admin}.service \
      "$masks"/{unbeholden-lnurl,barkd,rtl}.service "$masks/duplicity.timer"
systemctl daemon-reload
if [ "$(systemctl show -P LoadState duplicity.timer)" = loaded ]; then
  systemctl reset-failed duplicity.timer
  systemctl start duplicity.timer
fi
```

Remove the onion overrides only after verifying the keys of all services
you will enable. Leave any others disabled.
Make the verified configuration persistent with `nixos-rebuild switch`.
Remove only the temporary copies made here. Inspect the `/root/orchard-old.*`
directory printed during this restore. Use `rmdir` if empty. Otherwise
verify its contents before deleting it.

```bash
cd /root
rm -rf -- /root/restore /root/cdk-restore /root/orchard-restore /var/lib/lnd-restore
rm -f -- /root/backup-encryption-password
```
