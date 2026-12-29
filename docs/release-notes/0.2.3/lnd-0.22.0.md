#### lnd 0.22.0

`services.lnd` is updated from 0.21.8 to
[0.22.0](https://github.com/lightningnetwork/lnd/releases/tag/v0.22.0-beta). It is a security
release with critical fixes, and lnd's developers
[ask all node operators to update](https://lightning.engineering/posts/2026-12-18-lnd-0.22-launch/).
lnd 0.21 gets no more updates, including security fixes. bitcoinix builds lnd 0.22 from
source until nixpkgs has it.

lnd 0.22 also changes behaviour for operators:

- An invoice becomes `SETTLED` only when its payment is final. It becomes `CANCELED` when the
  payer takes the payment back on chain, even though lnd has released the preimage.
- lnd refuses to create invoices whose description contains line breaks or invisible
  characters, such as those in some emoji.
- lnd no longer opens or accepts channels without anchor outputs. Existing channels keep
  working.
- lnd's API and `lncli` no longer accept `sat_per_byte`, only `sat_per_vbyte`.
- lnd exits with a non-zero status when it shuts itself down after a failure, such as a failed
  health check. As before, systemd starts lnd again in each case.

Don't go back to lnd 0.21 once lnd 0.22 has started, because you can lose incoming payments, see
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/lnd-0.22.0.md).

If you use your own nixpkgs for bitcoinix's packages (`nix-bitcoin.useVersionLockedPkgs = false`
or `bitcoinix.inputs.nixpkgs.follows`) and its Go is older than 1.27.5, lnd stays at 0.21. A
warning then tells you so.

RTL's lnd macaroon now also allows the RPCs of RTL's new Offers tab. BOLT 12 offers are off by
default. lnd needs `protocol.bolt12-offers` and its native SQL database for them, which bitcoinix
doesn't enable.
