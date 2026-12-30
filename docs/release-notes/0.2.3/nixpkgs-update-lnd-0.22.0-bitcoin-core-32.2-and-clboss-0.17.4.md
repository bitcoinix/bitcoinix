#### nixpkgs update: lnd 0.22.0, Bitcoin Core 32.2 and clboss 0.17.4

The pinned nixpkgs (nixos-unstable) is updated from `cdaea047` (2026-12-24) to `0a961f2b`
(2026-12-29).

`services.lnd` is updated from 0.21.8 to
[0.22.0](https://github.com/lightningnetwork/lnd/releases/tag/v0.22.0-beta). It is a security
release with critical fixes, and lnd's developers
[ask all node operators to update](https://lightning.engineering/posts/2026-12-18-lnd-0.22-launch/).
lnd 0.21 gets no more updates, including security fixes.

lnd 0.22 also changes behaviour for operators:

- lnd doesn't start if its `alias` contains line breaks or invisible characters, such as those
  in some emoji. It also refuses to create or pay invoices with such a description.
- An invoice becomes `SETTLED` only when its payment is final. It becomes `CANCELED` when the
  payer takes the payment back on chain, even though lnd has released the preimage.
- lnd no longer opens or accepts channels without anchor outputs. Existing channels keep
  working.
- lnd's API and `lncli` no longer accept `sat_per_byte`, only `sat_per_vbyte`.
- lnd exits with a non-zero status when it shuts itself down after a failure, such as a failed
  health check. As before, systemd starts lnd again in each case.

Don't go back to lnd 0.21 once lnd 0.22 has started, because you can lose incoming payments, see
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/lnd-0.22.0.md).

RTL's lnd macaroon now also allows the RPCs of RTL's new Offers tab. BOLT 12 offers are off by
default. lnd needs `protocol.bolt12-offers` and its native SQL database for them, which
bitcoinix doesn't enable.

`services.bitcoind` is updated from 32.1 to
[32.2](https://bitcoincore.org/en/releases/32.2/), a bug fix release.

`services.clightning.plugins.clboss` is updated from 0.17.3 to
[0.17.4](https://github.com/ksedgwic/clboss/releases/tag/v0.17.4). It fixes a swap that could
be paid twice, and two of its defaults change:

- On mainnet, clboss now also uses the swap services SATS Routing (`satsrouting.exchange`) and
  Middle Way (`middle-way.space`), next to `boltz.exchange`. To choose the services yourself,
  set clboss's option `clboss-swap-providers` in `services.clightning.extraConfig`.
- clboss refuses swaps whose service takes more than 2% of the amount. Small swaps can exceed
  this while on-chain fees are high. `clboss-swap-max-provider-fee-ppm` changes the limit.

NBXplorer is updated from 2.6.25 to 2.6.27. BTCPay Server stays at 2.5.0.
