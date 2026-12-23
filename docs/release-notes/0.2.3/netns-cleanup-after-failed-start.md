#### netns-isolation cleans up after a failed namespace start

`netns-<service>` units now run their cleanup in `ExecStopPost` instead of `ExecStop`.
Before, if namespace setup failed after `ip netns add`, the namespace and veth link were
left behind and every later start failed with `File exists` until a reboot or manual
deletion. Upgrading restarts every netns-isolated service once. If a failed start of an
earlier version left a namespace behind, the first start after the upgrade still fails and
removes it. Then start the service again.
