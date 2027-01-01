#### Wallet services wait for their data disks

`lnd`, `clightning` and `barkd` now stay stopped if a configured data mount
fails. This prevents creating a new wallet underneath the mount point.
See [Upgrading to config version 0.2.3](../../upgrading/0.2.3/wallet-data-dir-mounts.md).
