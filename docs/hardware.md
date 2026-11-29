# Hardware requirements

## Platforms

bitcoinix supports two platforms:

- `x86_64-linux`: 64-bit Intel and AMD CPUs
- `aarch64-linux`: 64-bit ARM CPUs

Other platforms are not supported.

## Memory

* RAM: 2 GB. ECC memory is better. Additionally, it's recommended to use DDR4 memory with
  targeted row refresh (TRR) enabled (https://rambleed.com/).

## Disk space

Use a disk of at least 2 TB, preferably an SSD. An Electrum server (electrs or Fulcrum)
needs an unpruned Bitcoin Core node and adds its own index on top of it.

### Pruning

[`services.bitcoind.prune`](https://github.com/bitcoinix/bitcoinix/blob/master/modules/bitcoind.nix)
limits the block files to a target size in MiB and lowers the disk usage. The smallest
target that Bitcoin Core accepts is 550.

Not every service works on a pruned node:

- electrs and Fulcrum don't support pruning, and evaluation fails.
- mempool with `services.mempool.electrumServer` set to `"electrs"` (the default) or
  `"fulcrum"` enables `services.bitcoind.txindex`, and Bitcoin Core doesn't start with
  both pruning and the transaction index. With `"rbitcoin"`, mempool uses
  [rbitcoin](service/rbitcoin.md) as its node and Electrum server instead, and enables
  neither `txindex` nor electrs, so bitcoind can be pruned. rbitcoin keeps its own copy
  of the chain in its own data directory, which needs disk space of its own.
- Core Lightning works. Its `bcli` plugin fetches pruned blocks from peers.
