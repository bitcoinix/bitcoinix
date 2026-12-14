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
- bitcoinix patches populate to create `/var/src/.populate` and its lock private to
  their owner. If other users can access them, populate restricts the directory and
  replaces the lock once it holds it, so that deployment waits until other users
  release the old lock. The node also restricts the directory when it activates its
  configuration, for deployments with another populate.
  Otherwise every user on the node could read the run records, and hold the lock to
  make every deployment wait until they release it. A service that takes a shared
  lock on `/var/src/.populate/lock` must run as root, or as the user krops deploys
  as.
- bitcoinix patches populate to keep its ssh script and SSH connection socket in a
  private directory of their own if the path of `TMPDIR` on the deploying machine
  contains whitespace, quotes or other characters that rsync and ssh would split or
  expand.
  Unpatched, rsync could run a program another user created instead of populate's ssh
  script.
- bitcoinix patches populate to run its ssh scripts with `sh`, so deployments also
  work if `TMPDIR` on the deploying machine, or `/tmp` if `TMPDIR` is unset, is
  mounted `noexec`. Unpatched, populate writes the scripts there and fails to run
  them with `Permission denied`. krops 1.31.1 ran its ssh script from the Nix store.
- populate runs its commands on the node with `/bin/sh`, and needs `find`, `flock` and
  `rsync` there. NixOS has them by default. If one is missing, populate warns and
  builds it from the node's `<nixpkgs>`.
- krops itself now keeps its SSH connection's socket path short enough for macOS and
  for onion hosts, so bitcoinix no longer patches krops for this.
- `writeDeploy` still defaults `useNixOutputMonitor` to `false`, because with
  `nix-output-monitor` the deployment reports success even if evaluation or activation
  failed.
