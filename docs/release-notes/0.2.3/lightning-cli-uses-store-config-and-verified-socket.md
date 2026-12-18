#### lightning-cli ignores data-dir configs and checks the RPC socket

Previously, `lightning-cli` read `<dataDir>/config` and `<dataDir>/<network>/config`
when run by the operator or another member of group `clightning`, and followed symlinks
at `<dataDir>/<network>/lightning-rpc`. Because the `clightning` user owns those paths,
a compromised `clightning` service could use `include`, `rpc-file` or a symlinked
`lightning-rpc` to make the operator's `lightning-cli` open arbitrary operator-readable
files (or hang on a FIFO) or connect to arbitrary operator-accessible Unix sockets.

`services.clightning.cli` now passes `--conf` with a read-only config in the Nix store
containing only `network`, `lightning-dir` and `rpc-file`, along with
`--lightning-dir=<dataDir>` and `--network=<network>`, skipping both configs in the data
directory. A small C helper verifies `<dataDir>` (following symlinks on `<dataDir>`
itself), `<dataDir>/<network>` and `<dataDir>/<network>/lightning-rpc` without following
symlinks inside the data directory, checks ownership and socket type, and always passes
the verified descriptor via `--rpc-file=/proc/self/fd/<fd>`. Passing `--lightning-dir`
or a network option verifies the socket at that location under the same checks; a script
that relied on another directory's config for its network must now also pass
`--network=<network>`, because the wrapper pins this node's `--network` and skips that
config. `--conf` and `--rpc-file` are refused (exit 2), because the wrapper sets
`lightning-dir`, `network` and `rpc-file` itself and a caller's config could still
`include` other files (pass other options on the command line, and to reach another node
run `<clightning package>/bin/lightning-cli --conf=/dev/null --lightning-dir=<that node's dir> --rpc-file=<absolute path of its socket>`).
`--help`/`-h`, `--version`/`-V` and `help <command>` still work when `lightningd` is
stopped (falling back to `--rpc-file=/dev/null` instead of an unverified socket). Root
continues to run `lightning-cli` as the `clightning` user. See
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/lightning-cli-uses-store-config-and-verified-socket.md).
