#### TrustedCoin redacts the bitcoind RPC password

The TrustedCoin plugin now writes `<redacted>` in place of Core Lightning's
bitcoind RPC password in the `clightning` startup log. Earlier journal entries
can still contain the password.
