{ config, ... }:

{
  condition = config.services.clightning.enable;
  message = ''
    `lightning-cli` now reads a config in the Nix store instead of
    `<dataDir>/config` and `<dataDir>/<network>/config`, refuses a symlinked
    `<dataDir>/<network>` directory or `lightning-rpc` socket, and refuses
    `--conf` and `--rpc-file`. The wrapper sets `lightning-dir`, `network` and
    `rpc-file` itself, and a caller's config could still `include` other files;
    pass other options on the command line. A script that passed
    `--lightning-dir=<other>` and relied on `<other>/config` for its network
    must now also pass `--network=<network>`. To connect to another node, run
    `lightning-cli` from the `clightning` package with `--conf=/dev/null`,
    that node's `--lightning-dir` and `--rpc-file=<absolute path of its socket>`.
  '';
}
