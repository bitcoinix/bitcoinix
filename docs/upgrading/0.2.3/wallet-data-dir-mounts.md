#### Wallet services wait for their data disks

Check [wallet data directories on separate mounts](../../configuration.md#wallet-data-directories-on-separate-mounts)
before deploying. Stopping or restarting a mount through systemd now also
stops or restarts the wallet service. Only mounts declared in `fileSystems`
or `systemd.mounts` trigger the upgrade notice.

If a service ran while its disk was missing, wallet data may exist both on the
disk and underneath the mount point. Keep the service stopped and preserve
both copies until you identify the correct wallet and current state.
