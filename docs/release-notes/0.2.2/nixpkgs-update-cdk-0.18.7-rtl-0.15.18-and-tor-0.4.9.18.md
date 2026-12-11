#### nixpkgs update: CDK 0.18.7, RTL 0.15.18 and Tor 0.4.9.18

The pinned nixpkgs (nixos-unstable) is updated from `c5553051` (2026-12-01) to `a349d4b3`
(2026-12-09).

`cashu-cdk`, which provides `services.cdk-mintd` and `cdk-cli`, is updated from 0.18.3 to
[0.18.7](https://github.com/cashubtc/cdk/releases/tag/v0.18.7):

- The mint rejects spending conditions that repeat a tag, such as `locktime` or `pubkeys`,
  instead of using the first one. Short keyset IDs resolve only when they match a single
  keyset. HTLC verification falls back to the refund path when the receiver path fails, so
  expired HTLCs can be refunded.
- With Core Lightning, a melt fails if the BOLT12 invoice from `fetchinvoice` doesn't match
  the requested amount.
- In the `cdk-cli` wallet, a restore no longer makes unclaimed sent tokens or prepared sends
  spendable again. The wallet also verifies a keyset's keys against its ID, including keys
  it cached earlier.

`services.rtl` is updated from 0.15.17 to
[0.15.18](https://github.com/Ride-The-Lightning/RTL/releases/tag/v0.15.18), which reworks
logins and sessions:

- Reload RTL tabs that were open before the update. Until then they can't switch nodes or
  receive live updates.
- A login lasts at most one day. A session token is accepted only together with its session
  cookie, so scripts that reuse a token from the browser also need that cookie.
- Scripts that call the RTL API must select a node with `POST /api/conf/updateSelNode/...`
  instead of `GET`.
- RTL can cancel open lnd invoices. Its lnd macaroon (`services.lnd.macaroons.rtl`) also
  allows `/invoicesrpc.Invoices/CancelInvoice` for this.

Systems that take nixpkgs from bitcoinix (`nixpkgs.follows = "bitcoinix/nixpkgs"`, as in the
[flakes example](https://github.com/bitcoinix/bitcoinix/blob/master/examples/flakes/flake.nix)) also get Tor 0.4.9.18, which fixes two
security issues (TROVE-2026-074 and TROVE-2026-076), and Linux 6.18.67 as the default kernel.
