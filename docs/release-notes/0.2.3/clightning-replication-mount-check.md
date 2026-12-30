#### Core Lightning doesn't run without its replication mount

With `services.clightning.replication` and SSHFS or `encrypt`, clightning now checks
at each start that the replication mount is there and readable. Before, when the SSHFS
process had exited, clightning restarted and silently created a new replica on the
primary disk, while the remote replica became outdated.

If clightning doesn't start and its log names the mount, make sure that the replication
target is reachable, then run `systemctl restart clightning-replication-mounts`.
