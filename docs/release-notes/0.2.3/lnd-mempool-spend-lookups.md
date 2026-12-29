#### lnd can look up mempool spends

The RPC whitelist of the `public` bitcoind user now includes `gettxspendingprevout`.
lnd calls it to check whether a transaction in the mempool already spends one of its
outputs. Before, bitcoind denied the call and lnd treated the output as unspent in the
mempool. If your services use a bitcoind on another node, add the method to the
`rpcwhitelist` of the public RPC user there.
