#### lnd 0.22.0

Before you deploy, check whether these changes affect you:

- If you set `alias` in `services.lnd.extraConfig`, remove line breaks and invisible
  characters, such as the joiners in some emoji (👩‍💻). Otherwise lnd doesn't start.
- lnd refuses to create a BOLT 11 invoice whose description contains line breaks or
  invisible characters. It can't pay such an invoice either. In BTCPay Server, the
  store name, the item description and the order ID can be part of the Lightning
  description. Remove such characters there. Invoices that only commit to the hash of
  their description, like those of Unbeholden LNURL, aren't affected.
- lnd no longer opens or accepts channels without anchor outputs. Existing channels keep
  working. `protocol.no-anchors` in `services.lnd.extraConfig` has no effect any more.
  Remove it. lnd then also keeps an on-chain reserve for public anchor channels.
- lnd's API and `lncli` no longer accept `sat_per_byte`. Use `sat_per_vbyte`.
- An invoice becomes `SETTLED` only when its payment is final. Until then, lnd reports it
  as `ACCEPTED`, also after it has released the preimage. If the payer takes the payment
  back on chain, the invoice becomes `CANCELED`. So don't treat a canceled invoice's
  preimage as secret when the invoice has `preimage_released` set. If the payment had
  several parts, lnd keeps the parts it received, see `amt_paid_sat`.

**Don't go back to lnd 0.21**

Once lnd 0.22 has started, stay on it. Don't deploy an older bitcoinix release, and don't boot
or roll back to a system generation with lnd 0.21. lnd 0.21 can start with lnd 0.22's data,
but it doesn't know the new payment states:

- You can lose an incoming payment that lnd 0.22 hasn't finished settling. If its channel
  closes, lnd 0.21 doesn't claim the payment on chain, and the payer can take it back. If you
  already went back, deploy lnd 0.22 again at once.
- Once a payment has failed after lnd released its preimage, lnd 0.21 can't list invoices any
  more. This also breaks the services that list them.

You can only go back if lnd 0.22 has never started, for example because the deployment failed
before that. lnd's release notes describe a check for other cases, but a payment that arrives
after the check makes its result wrong. If lnd 0.22 doesn't start, find the cause with
`journalctl -u lnd` and fix it instead of going back. Never restore an older copy of lnd's data
directory either: with outdated channel states, you can lose the funds in your channels.

lnd's release notes list
[more breaking changes](https://github.com/lightningnetwork/lnd/blob/v0.22.0-beta/docs/release-notes/release-notes-0.22.0.md#breaking-changes),
for example for remote signing, simple taproot channels and programs of your own that use
lnd's API.
