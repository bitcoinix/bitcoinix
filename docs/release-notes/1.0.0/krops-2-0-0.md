#### krops 2.0.0

The [krops deployment](../../install.md#5-alternative-deploy-with-krops-legacy) uses krops
2.0.0 instead of 1.31.1 (see the
[changelog](https://cgit.krebsco.de/krops/tree/CHANGELOG.md?h=v2.0.0)). The commands
of the deployment shell and the arguments of `writeDeploy` and `writeCommand` don't
change. Changes for existing deployments:

- populate, which copies the sources to the node, is now a Rust program. The first
  deployment builds it on the deploying machine, which fetches its dependencies from
  crates.io. `krops.pkgs.populate-unwrapped` runs it.
- populate turns the sentinel `/var/src/.populate` into a directory if it is a file. It
  holds a lock on `/var/src/.populate/lock` while it runs and records each run in
  `/var/src/.populate/run.json`. krops 1.31.1 also accepts the directory, so you can
  still deploy with an older bitcoinix release.
- bitcoinix restricts `/var/src/.populate` to its owner when the node activates its
  configuration. Otherwise every user on the node could read the run records, and hold
  the lock to make every deployment wait until they release it. The first deployment
  with krops 2.0.0 creates the directory before it activates the configuration. To
  keep it private from the start, run this on the node before that deployment:
  `[ -d /var/src/.populate ] || rm -f /var/src/.populate; install -d -m 700 /var/src/.populate`
- populate refuses to run if `TMPDIR` or `XDG_RUNTIME_DIR` on the deploying machine
  contains whitespace, quotes or backslashes. rsync and ssh would split such a path,
  and rsync could run a program another user created instead of populate's ssh script.
- populate runs its commands on the node with `/bin/sh`, and needs `find`, `flock` and
  `rsync` there. NixOS has them by default. If one is missing, populate warns and
  builds it from the node's `<nixpkgs>`.
- krops itself now keeps its SSH connection's socket path short enough for macOS and
  for onion hosts, so bitcoinix no longer patches krops for this.
- `writeDeploy` still defaults `useNixOutputMonitor` to `false`, because with
  `nix-output-monitor` the deployment reports success even if evaluation or activation
  failed.
