#### Unbeholden LNURL 0.7.1

[Unbeholden LNURL](../../service/unbeholden-lnurl.md) is updated from v0.4.0 to v0.7.1,
which adds signed webhooks (`settings.notifications.webhooks`), a payments API
(`settings.payments.clients`) and LUD-18 payer data. The module grants the node
permissions these features need. With vouchers, the LND macaroon now also allows
`TrackPaymentV2`, which this release uses to track payouts. A config with only webhooks or
only payments clients is accepted. Payments clients and webhooks read their token or
signing key from a file: the module rejects `token` and `secret`, which would put them
in the Nix store. Duplicate voucher IDs, which the service now refuses at startup, fail
evaluation. With the onion service, evaluation fails if `trusted_proxies` or a payments
client's `allowed_ips` contains the address Tor connects from, and warns about payments
clients without `allowed_ips`. It also warns about payments clients without
namespace isolation.

v0.7.1 fixes the payments API problems in
[GHSA-5qpc-6rv4-34pp](https://github.com/unbeholdendev/unbeholden-lnurl/security/advisories/GHSA-5qpc-6rv4-34pp).
Bitcoinix never shipped the affected v0.6.0 or v0.7.0. Without an outbound proxy (`tor.proxy`), the service
now looks up Lightning Addresses only at public addresses.

ntfy now sends a message for every payment event. A voucher payout is titled
"Payment sent" instead of "Voucher claimed", so update any ntfy filter on the old
title. Failed payments are reported too.
