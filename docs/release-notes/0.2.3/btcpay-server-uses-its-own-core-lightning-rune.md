#### BTCPay Server uses its own Core Lightning rune

With `services.btcpayserver.lightningBackend = "clightning"`, BTCPay Server now connects to
Core Lightning through clnrest with its own rune, and it's no longer in the clightning
group. Before, it used lightningd's RPC socket, which allows every method. The rune allows
only the methods that BTCPay Server calls. So BTCPay Server can still pay invoices, make
Lightning payouts and open channels, which can also spend the node's funds. But it can't
withdraw on-chain funds, close channels, start plugins or create runes. BTCPay Server pins
clnrest's certificate, and Core Lightning's start restarts BTCPay Server when the
certificate changed. See [Lightning backend](../../service/btcpayserver.md#lightning-backend).

This backend now enables clnrest. It listens on 127.0.0.1:3010 by default, and it creates
the admin rune `admin-rune` in clightning's network dir unless you set
`services.clightning.plugins.clnrest.createAdminRune = false`. With netns-isolation,
BTCPay Server's namespace now connects to Core Lightning's.

Runes that BTCPay Server could read or create as a member of the clightning group, like
clnrest's admin rune, stay valid.
