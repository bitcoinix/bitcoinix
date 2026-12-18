#### lightning-cli ignores data-dir configs and checks the RPC socket

`services.clightning.cli` now passes `--conf` with a read-only config in the Nix store
containing only `network`, `lightning-dir` and `rpc-file`, along with
`--lightning-dir=<dataDir>` and `--network=<network>`, and no longer reads
`<dataDir>/config` or `<dataDir>/<network>/config`. It also verifies the target
`<dataDir>`, `<dataDir>/<network>` and `<dataDir>/<network>/lightning-rpc` (following
symlinks on `<dataDir>` itself, refusing symlinks on `<network>` and `lightning-rpc`,
and checking ownership and socket type) and passes the verified descriptor to
`lightning-cli` via `--rpc-file=/proc/self/fd/<fd>`.

The wrapper refuses caller `--conf` and `--rpc-file` flags (exit 2). The wrapper sets
`lightning-dir`, `network` and `rpc-file` itself, and a caller's config could still
`include` other files; pass other options on the command line. A script that passed
`--lightning-dir=<other>` and relied on `<other>/config` for its network must now also
pass `--network=<network>`, because the wrapper pins this node's `--network` and skips
`<other>/config` (otherwise it connects to `<other>/<this node's network>/lightning-rpc`
and can reach a different node). To connect to another node directly, run
`<clightning package>/bin/lightning-cli --conf=/dev/null --lightning-dir=<that node's dir> --rpc-file=<absolute path of its socket>`
(use an absolute socket path, or also pass `--network=<its network>`, because
`--conf=/dev/null` resolves a relative `--rpc-file` under `bitcoin`; the `--rpc-file`
error message prints the package binary path).

If `<dataDir>/<network>` or `<dataDir>/<network>/lightning-rpc` was a symlink, replace
it with a real directory and socket. A symlinked `services.clightning.dataDir` itself
continues to work as long as its target directory belongs to the `clightning` user or
root.
