#### Data directories can be set without quotes

The `dataDir` options and `services.clightning.replication.local.directory` now treat an
unquoted path, like `services.bitcoind.dataDir = /mnt/data/bitcoind;`, as the same path in
quotes. Before, Nix copied an existing directory into the Nix store and configured the
service with that read-only copy. Flakes refused a path outside the flake. If you used an
unquoted path before, remove the copy from the Nix store. Quoted paths and the defaults
were not affected. `services.barkd.dataDir` already worked this way.
