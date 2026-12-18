#### nixpkgs update: BTCPay Server 2.5.0 and CDK 0.18.8

The pinned nixpkgs (nixos-unstable) is updated from `a349d4b3` (2026-12-09) to `0e38b80e`
(2026-12-15).

`services.btcpayserver` is updated from 2.4.7 to
[2.5.0](https://github.com/btcpayserver/btcpayserver/releases/tag/v2.5.0), and NBXplorer from
2.6.23 to 2.6.25. BTCPay Server 2.5.0 closes 181 security advisory reports covering BTCPay
Server and BTCPayServer.Lightning. Among the fixes:

- Stronger protection against connections to private network services, including through
  store email settings.
- Stricter enforcement of account restrictions, sign-out and two-factor authentication.
- API key restrictions can no longer be bypassed through alternate API routes.
- Delayed or uncertain Lightning payout results no longer lead to duplicate payouts.

BTCPay Server 2.5.0 also changes behaviour for operators. On-chain payments need one
confirmation before an invoice settles. Payjoin and the Amazon S3, Azure Blob Storage and
Google Cloud Storage backends are removed. Checkout no longer bundles non-English
translations. Lightning connection strings ignore `certfilepath` and `allowinsecure`.
bitcoinix patches BTCPay Server to restore `certthumbprint`
([btcpayserver#7939](https://github.com/btcpayserver/btcpayserver/pull/7939)) and pins the
certificate of the node's lnd for `lightningBackend = "lnd"`. BTCPay Server restarts when
lnd starts with another certificate. setup-secrets restarts lnd when lnd's certificate
differs from the one lnd started with, for example after it replaced a missing certificate.
See
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/btcpay-server-2.5.0.md).

`cashu-cdk`, which provides `services.cdk-mintd` and `cdk-cli`, is updated from 0.18.7 to
[0.18.8](https://github.com/cashubtc/cdk/releases/tag/v0.18.8). The mint closes WebSocket
connections that send messages larger than 512 KiB, stops the backfill of a subscription when
the client unsubscribes or disconnects, and runs at most 32 backfills at a time.

Systems that take nixpkgs from bitcoinix (`nixpkgs.follows = "bitcoinix/nixpkgs"`, as in the
[flakes example](https://github.com/bitcoinix/bitcoinix/blob/master/examples/flakes/flake.nix)) also get
[nginx 1.30.9](https://nginx.org/en/CHANGES-1.30), which fixes six security issues in worker
processes, and Linux 6.18.68 as the default kernel.
