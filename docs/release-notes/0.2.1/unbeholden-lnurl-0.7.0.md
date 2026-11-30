#### Unbeholden LNURL 0.7.0

[Unbeholden LNURL](../../service/unbeholden-lnurl.md) is updated to v0.7.0, which adds
signed webhooks (`settings.notifications.webhooks`), a payments API
(`settings.payments.clients`) and LUD-18 payer data. The module grants the node
permissions these features need. With vouchers, the LND macaroon now also allows
`TrackPaymentV2`, which this release uses to track payouts. A config with only webhooks or
only payments clients is accepted. Payments clients and webhooks read their token or
signing key from a file: the module rejects `token` and `secret`, which would put them
in the Nix store.

ntfy now sends a message for every payment event. A voucher payout is titled
"Payment sent" instead of "Voucher claimed", so update any ntfy filter on the old
title. Failed payments are reported too.
